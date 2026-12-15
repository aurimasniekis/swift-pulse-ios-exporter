import Foundation
import os

/// Exponential backoff with equal jitter: delay ∈ [d/2, d], d = min(cap, base·factor^(attempt−1)), floored at
/// `minDelay` so there is never a tight retry loop. A server `Retry-After` raises the delay (capped).
public struct BackoffPolicy: Sendable, Equatable {
    public var base: TimeInterval = 2
    public var factor: Double = 2
    public var cap: TimeInterval = 900
    public var minDelay: TimeInterval = 1
    public var maxRetryAfter: TimeInterval = 3600

    public init() {}

    public func delay(attempt: Int, retryAfter: TimeInterval? = nil, random: Double) -> TimeInterval {
        let exponent = Double(max(attempt, 1) - 1)
        let d = min(cap, base * pow(factor, min(exponent, 30)))
        let jittered = max(minDelay, d / 2 + min(max(random, 0), 1) * d / 2)
        guard let retryAfter else { return jittered }
        return max(jittered, min(retryAfter, maxRetryAfter))
    }
}

public enum DeliveryPhase: Sendable, Equatable {
    case stopped
    case idle
    case sending(eventId: UUID, eventType: String)
    case waitingToRetry(until: Date, reason: String)
    case waitingForNetwork
    case pausedByUser
    /// Background execution is ending; the in-flight request was cancelled and the event stays queued.
    case suspended
    case blocked(BlockReason)
    case notConfigured(String)
    case storageUnavailable(String)

    public var label: String {
        switch self {
        case .stopped: "Stopped"
        case .idle: "Up to date"
        case .sending: "Sending"
        case .waitingToRetry: "Waiting to retry"
        case .waitingForNetwork: "Waiting for network"
        case .pausedByUser: "Paused"
        case .suspended: "Suspended in background"
        case .blocked(let reason): reason.title
        case .notConfigured: "Not configured"
        case .storageUnavailable: "Storage unavailable"
        }
    }
}

public struct DeliveryStatus: Sendable, Equatable {
    public var phase: DeliveryPhase = .stopped
    public var lastSuccessAt: Date?
    public var lastAttemptAt: Date?
    /// Latest actionable error (sanitized).
    public var lastError: String?
    public var lastErrorAt: Date?
    public var consecutiveFailures = 0
    // Session counters (since launch). Lifetime counters live in the store.
    public var sessionDelivered = 0
    public var sessionRetried = 0
    public var sessionDeadLettered = 0
    public var sessionDuplicates = 0

    public init() {}
}

public enum DeliveryWakeReason: Sendable, Equatable {
    case newEvent, networkChanged(available: Bool), configurationChanged, userResume, retryNow, foreground, backgroundTask
}

public struct ActiveEndpoint: Sendable, Equatable {
    public var destination: PulseDestination
    public var credential: Credential

    public init(destination: PulseDestination, credential: Credential) {
        self.destination = destination
        self.credential = credential
    }
}

public enum EndpointResolution: Sendable, Equatable {
    case ready(ActiveEndpoint)
    case notConfigured(String)
}

/// Delivers queued events one at a time, oldest first, removing each only after the server confirmed it.
///
/// - Exactly one loop and at most one request in flight (actor-isolated state, single task).
/// - At-least-once: a crash between server acceptance and local acknowledgement re-sends the same event (same id,
///   same `Idempotency-Key`); Pulse drops such retries within its 2-minute de-duplication window.
/// - Never sends events bound to a different destination than the configured one.
public actor DeliveryWorker {
    public static let deadLetterBlockThreshold = 3
    /// Minimum time between a 401 and a manual resume with unchanged credentials.
    public static let authResumeCooldown: TimeInterval = 30

    private let store: EventStore
    private let transport: any PulseTransport
    private let endpointProvider: @Sendable () async -> EndpointResolution
    private let networkAvailable: @Sendable () async -> Bool
    private let time: any TimeSource
    private let random: @Sendable () -> Double
    private let wake: WakeSignal<DeliveryWakeReason>
    public let backoff: BackoffPolicy

    public private(set) var status = DeliveryStatus()
    private var observer: (@Sendable (DeliveryStatus) -> Void)?
    private var loop: Task<Void, Never>?
    private var inFlight: Task<TransportResult, Never>?
    private var userPaused = false
    private var suspended = false
    private var block: BlockReason?
    private var lastAuthFailureAt: Date?
    private var consecutiveDeadLetters = 0

    public init(
        store: EventStore, transport: any PulseTransport, backoff: BackoffPolicy = BackoffPolicy(),
        time: any TimeSource = SystemTimeSource(), sleeper: any Sleeper = TaskSleeper(),
        random: @escaping @Sendable () -> Double = { Double.random(in: 0...1) },
        networkAvailable: @escaping @Sendable () async -> Bool,
        endpoint: @escaping @Sendable () async -> EndpointResolution
    ) {
        self.store = store
        self.transport = transport
        self.backoff = backoff
        self.time = time
        self.random = random
        self.networkAvailable = networkAvailable
        self.endpointProvider = endpoint
        self.wake = WakeSignal(sleeper: sleeper)
    }

    public func setObserver(_ observer: (@Sendable (DeliveryStatus) -> Void)?) {
        self.observer = observer
        observer?(status)
    }

    public func start(paused: Bool) {
        userPaused = paused
        guard loop == nil else { return }
        loop = Task { [weak self] in await self?.run() }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        inFlight?.cancel()
        setPhase(.stopped)
    }

    public func wake(_ reason: DeliveryWakeReason) {
        Task { await wake.signal(reason) }
    }

    public func setUserPaused(_ paused: Bool) {
        userPaused = paused
        wake(.userResume)
        if paused { setPhase(.pausedByUser) }
    }

    /// Clears a block after the user fixed something. For an authentication block with unchanged credentials, a
    /// short cooldown applies so repeated taps cannot rack up 401s (Pulse bans after 5 in 10 minutes).
    /// - Returns: false when refused because of the cooldown.
    @discardableResult
    public func resumeAfterBlock(credentialsChanged: Bool) -> Bool {
        if case .authenticationRejected = block, !credentialsChanged, let at = lastAuthFailureAt,
            time.now().timeIntervalSince(at) < Self.authResumeCooldown
        {
            return false
        }
        block = nil
        consecutiveDeadLetters = 0
        wake(.userResume)
        return true
    }

    /// Endpoint, credential or destination binding changed: re-evaluate everything.
    public func configurationChanged() {
        block = nil
        consecutiveDeadLetters = 0
        wake(.configurationChanged)
    }

    /// Background time is ending: cancel the in-flight request (the event stays queued, unchanged) and stop sending.
    public func suspend() {
        suspended = true
        inFlight?.cancel()
        setPhase(.suspended)
    }

    public func resumeExecution(_ reason: DeliveryWakeReason) {
        suspended = false
        wake(reason)
    }

    /// For background tasks: waits until the worker is no longer sending and has nothing immediately sendable,
    /// or until `timeout`.
    public func waitUntilSettled(timeout: Duration, pollEvery: Duration = .milliseconds(250), sleeper: any Sleeper = TaskSleeper()) async -> DeliveryPhase {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline, !Task.isCancelled {
            switch status.phase {
            case .sending: break
            case .idle, .waitingToRetry, .waitingForNetwork, .pausedByUser, .blocked, .notConfigured, .stopped,
                .storageUnavailable, .suspended:
                return status.phase
            }
            try? await sleeper.sleep(for: pollEvery)
        }
        return status.phase
    }

    // MARK: Loop

    private func run() async {
        while !Task.isCancelled {
            if userPaused {
                setPhase(.pausedByUser)
                _ = await wake.wait()
                continue
            }
            if suspended {
                setPhase(.suspended)
                _ = await wake.wait()
                continue
            }
            if let block {
                setPhase(.blocked(block))
                _ = await wake.wait()
                continue
            }
            guard case .ready(let endpoint) = await endpointProvider() else {
                if case .notConfigured(let why) = await endpointProvider() { setPhase(.notConfigured(why)) }
                _ = await wake.wait()
                continue
            }
            let head: QueuedEventRecord?
            do {
                head = try await store.nextPending(destination: endpoint.destination.fingerprint)
            } catch {
                setPhase(.storageUnavailable(error.userMessage))
                _ = await wake.wait(timeout: .seconds(60))
                continue
            }
            guard let head else {
                setPhase(.idle)
                _ = await wake.wait()
                continue
            }
            if !(await networkAvailable()) {
                setPhase(.waitingForNetwork)
                // Path changes wake us; the timeout re-checks in case a change notification was missed.
                _ = await wake.wait(timeout: .seconds(backoff.cap))
                continue
            }
            if userPaused || suspended || block != nil || Task.isCancelled { continue }
            await attempt(head, endpoint: endpoint)
        }
    }

    private func attempt(_ head: QueuedEventRecord, endpoint: ActiveEndpoint) async {
        let event = head.event
        setPhase(.sending(eventId: event.id, eventType: event.type.rawValue))
        status.lastAttemptAt = time.now()

        let prepared: PreparedRequest
        do {
            prepared = try PulseEventAdapter.prepare(event, destination: endpoint.destination)
        } catch {
            await deadLetter(event, reason: "The event could not be encoded: \(describe(error))", httpStatus: nil, latencyMs: 0)
            return
        }

        let transport = self.transport
        let credential = endpoint.credential
        let task = Task { await transport.send(prepared, credential: credential) }
        inFlight = task
        let result = await task.value
        inFlight = nil

        let now = time.now()
        let outcome = ResponseClassifier.classify(result, now: now)
        let (httpStatus, latency) = Self.meta(result)

        switch outcome {
        case .delivered(let ack):
            let duplicate = ack?.duplicate ?? false
            let log = DeliveryLogEntry(
                at: now, eventId: event.id, eventType: event.type.rawValue, outcome: .delivered, httpStatus: httpStatus,
                message: nil, latencyMs: latency, duplicate: duplicate, serverSequence: ack?.seq)
            do {
                try await store.markDelivered(id: event.id, log: log)
            } catch {
                // The server has it but we could not record that. The event stays queued and will be re-sent with the
                // same Idempotency-Key (de-duplicated by Pulse within 2 minutes). Surface it; don't spin.
                recordError("Delivered, but the local queue could not be updated: \(error.userMessage)", at: now)
                setPhase(.storageUnavailable(error.userMessage))
                _ = await wake.wait(timeout: .seconds(30))
                return
            }
            status.lastSuccessAt = now
            status.consecutiveFailures = 0
            status.sessionDelivered += 1
            if duplicate { status.sessionDuplicates += 1 }
            consecutiveDeadLetters = 0
            if status.lastError != nil, !(status.lastErrorAt.map { now.timeIntervalSince($0) < 1 } ?? false) {
                status.lastError = nil
            }
            publish()

        case .retry(let after, let reason, let connectivity):
            status.consecutiveFailures += 1
            status.sessionRetried += 1
            let message = Redactor.redact(reason, secrets: [credential.value])
            recordError(message, at: now)
            try? await store.recordRetry(
                id: event.id, message: message,
                log: DeliveryLogEntry(
                    at: now, eventId: event.id, eventType: event.type.rawValue, outcome: .retrying, httpStatus: httpStatus,
                    message: message, latencyMs: latency))
            let delay = backoff.delay(attempt: status.consecutiveFailures, retryAfter: after, random: random())
            Logger.delivery.notice("Retrying in \(delay, format: .fixed(precision: 1)) s: \(message, privacy: .public)")
            await waitBeforeRetry(delay: delay, reason: message, connectivity: connectivity)

        case .deadLetter(let reason):
            await deadLetter(event, reason: Redactor.redact(reason, secrets: [credential.value]), httpStatus: httpStatus, latencyMs: latency)

        case .block(let reason):
            let sanitized = Self.sanitize(reason, secrets: [credential.value])
            block = sanitized
            if sanitized.isAuthentication { lastAuthFailureAt = now }
            recordError(sanitized.message, at: now)
            try? await store.recordOutcome(
                DeliveryLogEntry(
                    at: now, eventId: event.id, eventType: event.type.rawValue, outcome: .blocked, httpStatus: httpStatus,
                    message: sanitized.message, latencyMs: latency),
                attemptedId: event.id, message: sanitized.message)
            setPhase(.blocked(sanitized))

        case .cancelled:
            try? await store.recordOutcome(
                DeliveryLogEntry(
                    at: now, eventId: event.id, eventType: event.type.rawValue, outcome: .cancelled, httpStatus: nil,
                    message: "Cancelled; the event stays queued.", latencyMs: latency))
            if !suspended {
                // Not cancelled by us: avoid a tight loop.
                _ = await wake.wait(timeout: .seconds(backoff.minDelay))
            }
        }
    }

    private func deadLetter(_ event: TelemetryEvent, reason: String, httpStatus: Int?, latencyMs: Int) async {
        let now = time.now()
        consecutiveDeadLetters += 1
        status.sessionDeadLettered += 1
        recordError(reason, at: now)
        try? await store.markFailed(
            id: event.id, reason: reason,
            log: DeliveryLogEntry(
                at: now, eventId: event.id, eventType: event.type.rawValue, outcome: .deadLettered, httpStatus: httpStatus,
                message: reason, latencyMs: latencyMs))
        if consecutiveDeadLetters >= Self.deadLetterBlockThreshold {
            // Several different events rejected in a row: almost certainly a configuration problem (e.g. an invalid
            // subject in the URL). Stop instead of moving the whole queue to the failed state.
            block = .configuration(
                "The server rejected \(consecutiveDeadLetters) events in a row. Delivery is paused to keep the rest of the queue intact. Last error: \(reason)"
            )
        }
        publish()
    }

    private func waitBeforeRetry(delay: TimeInterval, reason: String, connectivity: Bool) async {
        var remaining = delay
        let until = time.now().addingTimeInterval(delay)
        setPhase(.waitingToRetry(until: until, reason: reason))
        while remaining > 0, !Task.isCancelled {
            guard let woken = await wake.wait(timeout: .seconds(remaining)) else { return }  // timer elapsed
            switch woken {
            case .retryNow, .userResume, .configurationChanged, .backgroundTask:
                return
            case .networkChanged(let available) where available && connectivity:
                return
            default:
                // New events, foreground transitions etc. must not shorten the backoff.
                if userPaused || suspended { return }
                remaining = until.timeIntervalSince(time.now())
            }
        }
    }

    private func recordError(_ message: String, at date: Date) {
        status.lastError = message
        status.lastErrorAt = date
        publish()
    }

    private func setPhase(_ phase: DeliveryPhase) {
        guard status.phase != phase else { return }
        status.phase = phase
        publish()
    }

    private func publish() { observer?(status) }

    private static func meta(_ result: TransportResult) -> (Int?, Int) {
        switch result {
        case .success(let r): (r.status, r.latencyMs)
        case .failure: (nil, 0)
        }
    }

    private static func sanitize(_ reason: BlockReason, secrets: [String]) -> BlockReason {
        let r = { (m: String) in Redactor.redact(m, secrets: secrets) }
        switch reason {
        case .authenticationRejected(let m): return .authenticationRejected(r(m))
        case .forbidden(let m): return .forbidden(r(m))
        case .endpointNotFound(let m): return .endpointNotFound(r(m))
        case .redirect(let m): return .redirect(r(m))
        case .configuration(let m): return .configuration(r(m))
        }
    }
}
