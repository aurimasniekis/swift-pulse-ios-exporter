import Foundation
import os

public struct RecorderIdentity: Sendable, Equatable {
    public var installationId: String
    public var deviceLabel: String?
    public var producer: ProducerInfo

    public init(installationId: String, deviceLabel: String?, producer: ProducerInfo) {
        self.installationId = installationId
        self.deviceLabel = deviceLabel
        self.producer = producer
    }
}

public enum RecordOutcome: Sendable, Equatable {
    case stored(TelemetryEvent)
    /// Storage is temporarily unavailable (locked before first unlock); held in memory until it opens.
    case buffered
    /// Not recorded; the reason is surfaced to the user.
    case refused(StorageError)
}

public struct RecorderStatus: Sendable, Equatable {
    public var sessionRecorded = 0
    public var sessionRefused = 0
    public var buffered = 0
    /// Events lost because the in-memory buffer overflowed while storage was unavailable.
    public var lostWhileUnavailable = 0
    public var lastError: StorageError?
    public var lastErrorAt: Date?

    public init() {}
}

/// Stamps drafts (installation id, label, producer, recording time) and persists them transactionally before any
/// delivery is attempted. While the database is locked (before first unlock after a reboot), events are held in a
/// bounded in-memory buffer and flushed in order once it opens; overflow is counted and reported, never hidden.
public actor EventRecorder {
    public static let defaultBufferCapacity = 1_000

    private var store: EventStore?
    private var identity: RecorderIdentity
    private var destination: String?
    private let time: any TimeSource
    private let bufferCapacity: Int
    private var buffer: [(event: TelemetryEvent, destination: String?)] = []
    public private(set) var status = RecorderStatus()
    private var observers: [@Sendable (TelemetryEvent) async -> Void] = []
    private var statusObserver: (@Sendable (RecorderStatus) -> Void)?

    public init(
        store: EventStore?, identity: RecorderIdentity, destination: String?, time: any TimeSource = SystemTimeSource(),
        bufferCapacity: Int = EventRecorder.defaultBufferCapacity
    ) {
        self.store = store
        self.identity = identity
        self.destination = destination
        self.time = time
        self.bufferCapacity = bufferCapacity
    }

    /// Called with every stored event (delivery wake-up, UI history, geocoding candidates).
    public func addObserver(_ observer: @escaping @Sendable (TelemetryEvent) async -> Void) {
        observers.append(observer)
    }

    public func setStatusObserver(_ observer: (@Sendable (RecorderStatus) -> Void)?) {
        statusObserver = observer
        observer?(status)
    }

    public func setIdentity(_ identity: RecorderIdentity) { self.identity = identity }
    public func setDestination(_ fingerprint: String?) { destination = fingerprint }
    public var currentIdentity: RecorderIdentity { identity }

    /// Attach the store once it could be opened (e.g. after the first unlock) and flush the buffer.
    public func attach(store: EventStore) async {
        self.store = store
        await flushBuffer()
    }

    @discardableResult
    public func record(_ draft: EventDraft) async -> RecordOutcome {
        let event = TelemetryEvent(
            id: draft.id, installationId: identity.installationId, deviceLabel: identity.deviceLabel, type: draft.type,
            occurredAt: draft.occurredAt, recordedAt: time.now(), sequence: 0, producer: identity.producer,
            context: draft.context, payload: draft.payload)
        // Keep order: while a buffer exists, new events queue behind it.
        if store != nil, !buffer.isEmpty { await flushBuffer() }
        if store == nil || !buffer.isEmpty { return bufferEvent(event) }
        return await persist(event, destination: destination)
    }

    /// Writes buffered events in order. Stops at the first failure (they stay buffered).
    @discardableResult
    public func flushBuffer() async -> Int {
        guard let store else { return 0 }
        var written = 0
        while let first = buffer.first {
            do {
                let stored = try await store.enqueue(first.event, destination: first.destination)
                buffer.removeFirst()
                written += 1
                status.sessionRecorded += 1
                await notify(stored)
            } catch .protectedDataUnavailable {
                break
            } catch {
                // Permanent refusal (full disk, queue limit): these events cannot be stored. Report, then drop them
                // from memory so the newest observations are not blocked forever.
                buffer.removeFirst()
                refuse(error)
            }
        }
        status.buffered = buffer.count
        publish()
        return written
    }

    private func persist(_ event: TelemetryEvent, destination: String?) async -> RecordOutcome {
        guard let store else { return bufferEvent(event) }
        do {
            let stored = try await store.enqueue(event, destination: destination)
            status.sessionRecorded += 1
            if status.lastError != nil { status.lastError = nil }
            publish()
            await notify(stored)
            return .stored(stored)
        } catch .protectedDataUnavailable {
            return bufferEvent(event)
        } catch .unavailable(let message) {
            Logger.recorder.error("Store unavailable, buffering: \(message, privacy: .public)")
            return bufferEvent(event)
        } catch {
            refuse(error)
            try? await store.increment(.refused)
            return .refused(error)
        }
    }

    private func bufferEvent(_ event: TelemetryEvent) -> RecordOutcome {
        guard buffer.count < bufferCapacity else {
            status.lostWhileUnavailable += 1
            status.lastError = .protectedDataUnavailable
            status.lastErrorAt = time.now()
            publish()
            return .refused(.protectedDataUnavailable)
        }
        buffer.append((event, destination))
        status.buffered = buffer.count
        status.lastError = .protectedDataUnavailable
        status.lastErrorAt = time.now()
        publish()
        return .buffered
    }

    private func refuse(_ error: StorageError) {
        status.sessionRefused += 1
        status.lastError = error
        status.lastErrorAt = time.now()
        Logger.recorder.error("Event refused: \(error.userMessage, privacy: .public)")
        publish()
    }

    private func notify(_ event: TelemetryEvent) async {
        for observer in observers { await observer(event) }
    }

    private func publish() { statusObserver?(status) }
}

// MARK: - Location filtering

/// A location reading in platform-neutral form (converted from `CLLocation` by the app).
public struct LocationReading: Sendable, Equatable {
    public var coordinate: Coordinate
    public var horizontalAccuracyM: Double
    public var timestamp: Date
    public var speedMps: Double?
    public var speedAccuracyMps: Double?
    /// `standard`, `significant_change`, `visit`, `one_shot`.
    public var trigger: String

    public init(
        coordinate: Coordinate, horizontalAccuracyM: Double, timestamp: Date, speedMps: Double? = nil,
        speedAccuracyMps: Double? = nil, trigger: String = "standard"
    ) {
        self.coordinate = coordinate
        self.horizontalAccuracyM = horizontalAccuracyM
        self.timestamp = timestamp
        self.speedMps = speedMps
        self.speedAccuracyMps = speedAccuracyMps
        self.trigger = trigger
    }
}

public struct LocationFilterSettings: Codable, Sendable, Equatable {
    /// Samples closer than this to the previous recorded one are skipped (unless `maxSilenceS` elapsed).
    public var minDistanceM: Double = 10
    /// Bursts closer together than this are de-duplicated.
    public var minIntervalS: Double = 1
    /// Even when not moving, record one sample at least this often (only when the OS delivers callbacks).
    public var maxSilenceS: Double = 300
    /// Fixes worse than this are dropped. Nil keeps everything (approximate-location users get ~km accuracy).
    public var maxHorizontalAccuracyM: Double?

    public init() {}
}

public enum LocationFilterVerdict: Sendable, Equatable {
    case accept
    case reject(String)
}

/// Rejects invalid readings and applies movement/de-duplication thresholds. Never alters a reading's timestamp:
/// delayed callbacks keep their original measurement time.
public struct LocationFilter: Sendable {
    public var settings: LocationFilterSettings
    public private(set) var lastAccepted: LocationReading?

    public init(settings: LocationFilterSettings = LocationFilterSettings()) { self.settings = settings }

    public mutating func evaluate(_ r: LocationReading) -> LocationFilterVerdict {
        guard r.coordinate.isValid else { return .reject("invalid_coordinate") }
        guard r.horizontalAccuracyM >= 0, r.horizontalAccuracyM.isFinite else { return .reject("invalid_accuracy") }
        if let max = settings.maxHorizontalAccuracyM, r.horizontalAccuracyM > max { return .reject("inaccurate") }
        if let last = lastAccepted {
            if r.timestamp <= last.timestamp { return .reject("not_newer_than_last") }
            let elapsed = r.timestamp.timeIntervalSince(last.timestamp)
            // System-initiated wakes (significant change, visits) are always worth recording.
            if r.trigger == "standard" {
                if elapsed < settings.minIntervalS { return .reject("burst") }
                let moved = last.coordinate.distance(to: r.coordinate)
                if moved < settings.minDistanceM && elapsed < settings.maxSilenceS { return .reject("below_movement_threshold") }
            }
        }
        lastAccepted = r
        return .accept
    }

    public mutating func reset() { lastAccepted = nil }
}

/// Opportunistic heartbeat: due when the interval elapsed *and* the app happens to be running. Never back-filled.
public struct HeartbeatPolicy: Sendable, Equatable {
    public var intervalS: Double
    public private(set) var lastAt: Date?

    public init(intervalS: Double = 900, lastAt: Date? = nil) {
        self.intervalS = intervalS
        self.lastAt = lastAt
    }

    public mutating func takeIfDue(now: Date, force: Bool = false) -> Bool {
        if !force, let lastAt, now.timeIntervalSince(lastAt) < intervalS, now >= lastAt { return false }
        lastAt = now
        return true
    }
}
