import CoreLocation
import Foundation
import Observation
import OSLog
import PulseExporterCore
import UIKit

/// A point of the in-memory map trail (bounded; never persisted).
struct TrailPoint: Identifiable, Equatable {
    let id = UUID()
    var coordinate: Coordinate
    var at: Date
    var accuracyM: Double
}

/// An event recorded during this session, for the Events tab.
/// An event recorded during this app session, kept in memory (bounded) so it can still be inspected after it was
/// delivered and removed from the queue.
struct RecentEvent: Identifiable, Equatable {
    var event: TelemetryEvent
    var id: UUID { event.id }
    var type: EventType { event.type }
    var occurredAt: Date { event.occurredAt }
    var sequence: Int64 { event.sequence }
}

struct ConnectionTestResult: Equatable {
    struct Step: Equatable, Identifiable {
        var id: String { title }
        var title: String
        var ok: Bool?
        var detail: String
    }
    var at: Date
    var steps: [Step]
    var succeeded: Bool { steps.allSatisfy { $0.ok != false } }
}

/// Composition root and UI state. Owns every service and wires sensors → recorder → store → delivery worker.
///
/// All UI-facing state lives here and is updated on the main actor. Heavy work happens in the core actors.
@Observable
@MainActor
final class AppModel {
    // MARK: Identity and settings

    let launch: LaunchConfiguration
    let producer: ProducerInfo
    @ObservationIgnored let settingsStore: any SettingsStore
    @ObservationIgnored let secretStore: any SecretStore
    private(set) var installationId: String
    private(set) var settings: AppSettings

    // MARK: Services

    @ObservationIgnored private(set) var store: EventStore?
    @ObservationIgnored let recorder: EventRecorder
    @ObservationIgnored private(set) var worker: DeliveryWorker?
    @ObservationIgnored private(set) var geocoding: GeocodingCoordinator?
    @ObservationIgnored private(set) var geocodeCache: GeocodeCacheStore?
    @ObservationIgnored private(set) var zoneStore: GeozoneStore?
    @ObservationIgnored let transport: any PulseTransport
    @ObservationIgnored let geocoder: any ReverseGeocoding
    @ObservationIgnored let endpointBox = EndpointBox()
    @ObservationIgnored let backlogBox = BacklogBox()
    @ObservationIgnored let location = LocationProvider()
    @ObservationIgnored let motion = MotionProvider()
    @ObservationIgnored let barometer = BarometerProvider()
    @ObservationIgnored var pedometerSummaryInFlight = false
    /// The latest fix clear enough to judge zones with (see `ZoneFixClassifier`).
    @ObservationIgnored var lastZoneFix: (coordinate: Coordinate, accuracyM: Double, at: Date)?
    @ObservationIgnored let health = HealthProvider()
    @ObservationIgnored var healthSyncInFlight = false
    /// Last outcome of the daily Health summary, for Settings.
    var healthStatus: String?
    var healthNeedsAuthorization = true
    /// Steps since local midnight measured by this iPhone (Core Motion), for the dashboard.
    var stepsToday: Int?
    var stepsTodayAt: Date?
    @ObservationIgnored let device = DeviceStateProvider()
    @ObservationIgnored let network = NetworkPathProvider()
    @ObservationIgnored let zoneMonitor = GeozoneMonitor.shared
    @ObservationIgnored let adaptive: AdaptiveProfileController
    @ObservationIgnored var filter: LocationFilter
    @ObservationIgnored var heartbeat: HeartbeatPolicy
    @ObservationIgnored let log = Logger(subsystem: LogSubsystem.name, category: "app")
    @ObservationIgnored var refreshTask: Task<Void, Never>?
    @ObservationIgnored var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored var lastAuthorization: CLAuthorizationStatus?
    @ObservationIgnored var lastAccuracy: CLAccuracyAuthorization?
    @ObservationIgnored var lastMotionAuthorization: String?
    @ObservationIgnored var lastConnectionTestAuthFailure: Date?
    @ObservationIgnored private var started = false

    // MARK: Observable state

    var currentFingerprint: String?
    var credentialConfigured = false
    var delivery = DeliveryStatus()
    var recorderStatus = RecorderStatus()
    var geocodingStatus = GeocodingStatus()
    var resolvedPlace: ResolvedPlace?
    var queue = QueueStats()
    var counters = LifetimeCounters()
    var recentLog: [DeliveryLogEntry] = []
    var capabilities = CapabilityMatrix()
    var lastLocation: LocationSamplePayload?
    var lastLocationAt: Date?
    var trail: [TrailPoint] = []
    var lastActivity: MotionProvider.ActivityReading?
    var lastActivityAt: Date?
    var deviceSnapshot: DeviceStateProvider.Snapshot?
    var networkPath: NetworkPathPayload?
    var effectiveProfile: EffectiveProfile?
    var profileReason: String?
    var zones: [Geozone] = []
    var zoneStatuses: [UUID: ZoneMonitoringStatus] = [:]
    var storageProblem: StorageError?
    var storeNotes: [String] = []
    var isForeground = UIApplication.shared.applicationState != .background
    var recentEvents: [RecentEvent] = []
    var lastConnectionTest: ConnectionTestResult?
    var connectionTestRunning = false
    var locationError: String?
    var launchReason: String?
    let sessionStartedAt = Date()

    static let trailCapacity = 200
    static let recentEventsCapacity = 100

    init(launch: LaunchConfiguration = .current()) {
        self.launch = launch
        let producer = ProducerInfo.current()
        self.producer = producer
        if launch.uiTesting {
            var initial = AppSettings()
            initial.onboardingCompleted = launch.skipOnboarding
            settingsStore = InMemorySettingsStore(initial)
            secretStore = InMemorySecretStore()
            transport = AcceptingTransport()
        } else {
            settingsStore = UserDefaultsSettingsStore()
            secretStore = KeychainSecretStore()
            transport = PulseHTTPClient(userAgent: "PulseExporter/\(producer.appVersion) (\(producer.osName) \(producer.osVersion))")
        }
        geocoder = MapKitReverseGeocoder()
        let loaded = settingsStore.load()
        settings = loaded
        let installation = settingsStore.installationId()
        installationId = installation
        adaptive = AdaptiveProfileController(settings: loaded.adaptive)
        filter = LocationFilter(settings: loaded.locationFilter)
        heartbeat = HeartbeatPolicy(intervalS: loaded.heartbeatIntervalS)
        recorder = EventRecorder(
            store: nil,
            identity: RecorderIdentity(installationId: installation, deviceLabel: loaded.deviceLabel, producer: producer),
            destination: nil)
    }

    var identity: RecorderIdentity {
        RecorderIdentity(installationId: installationId, deviceLabel: settings.deviceLabel, producer: producer)
    }

    // MARK: Startup

    /// Idempotent. Called once from the app delegate as early as possible (background relaunches included).
    func start(launchedInBackground: Bool = false, launchReason: String? = nil) async {
        guard !started else { return }
        started = true
        self.launchReason = launchReason
        resolveEndpoint()
        await recorder.setDestination(currentFingerprint)
        await recorder.setStatusObserver { [weak self] status in
            Task { @MainActor in self?.recorderStatus = status }
        }
        await recorder.addObserver { [weak self] event in
            await self?.didStore(event)
        }
        wireProviders()
        network.start()
        await openStorage()
        await reconcileZones()
        applyCollection()
        refreshCapabilities()
        if settings.healthDailySummaryEnabled { await refreshHealthAuthorization() }
        if launch.seedDemoData { await seedDemoData() }
        if settings.collectionEnabled, settings.lifecycleEnabled {
            // A scene-based app is still in the background state during didFinishLaunching even when the user opened
            // it, so whether this was a background (system) launch is only known once a scene does or does not
            // become active. Wait briefly for that instead of trusting the launch-time state.
            let launchedAt = Date()
            Task {
                var foreground = isForeground
                for _ in 0..<30 where !foreground {
                    try? await Task.sleep(for: .milliseconds(100))
                    foreground = isForeground
                }
                await record(
                    .appLifecycle(
                        LifecyclePayload(
                            transition: "launch", launchedInBackground: !foreground,
                            launchReason: foreground ? "user" : (launchReason ?? "system"))),
                    occurredAt: launchedAt)
            }
        }
        await maybeHeartbeat(trigger: "launch")
        scheduleRefresh()
    }

    /// Opens (or retries opening) the database. Before first unlock the recorder keeps buffering in memory.
    func openStorage() async {
        guard store == nil else { return }
        let location: PersistentStack.Location
        if launch.uiTesting {
            location = .inMemory
        } else {
            do {
                location = .file(try PersistentStack.defaultStoreURL())
            } catch {
                storageProblem = .unavailable(error.localizedDescription)
                return
            }
        }
        let protectedDataAvailable = UIApplication.shared.isProtectedDataAvailable
        let stack: PersistentStack
        do {
            stack = try PersistentStack.open(location: location, isProtectedDataAvailable: { protectedDataAvailable })
        } catch {
            storageProblem = error
            log.error("Store unavailable: \(error.userMessage, privacy: .public)")
            return
        }
        storageProblem = nil
        if let from = stack.report.migratedFrom { storeNotes.append("Migrated database from model \(from).") }
        if let quarantined = stack.report.quarantinedTo {
            storeNotes.append("An unreadable database was moved aside to \(quarantined.lastPathComponent); a new one was created.")
        }
        let store = EventStore(stack: stack, limits: settings.storage, freeDiskSpace: { DiskSpace.available() })
        self.store = store
        zoneStore = GeozoneStore(stack: stack)
        let cache = GeocodeCacheStore(stack: stack)
        geocodeCache = cache
        try? await cache.purge(olderThan: Date().addingTimeInterval(-settings.geocoding.cachePolicy.ttl))

        let network = self.network
        let endpointBox = self.endpointBox
        let worker = DeliveryWorker(
            store: store, transport: transport, networkAvailable: { network.isAvailable },
            endpoint: { endpointBox.resolution })
        await worker.setObserver { [weak self] status in
            Task { @MainActor in self?.delivery = status }
        }
        self.worker = worker

        let backlogBox = self.backlogBox
        let geocoding = GeocodingCoordinator(
            geocoder: geocoder, cache: cache, settings: settings.geocoding,
            networkAvailable: { network.isAvailable }, uploadBacklog: { backlogBox.count },
            zonesContaining: { [weak self] coordinate, accuracy in
                await self?.zoneNames(containing: coordinate, accuracyM: accuracy) ?? []
            },
            emit: { [weak self] draft in await self?.recordGeocoded(draft) })
        await geocoding.setStatusObserver { [weak self] status, place in
            Task { @MainActor in
                self?.geocodingStatus = status
                self?.resolvedPlace = place
            }
        }
        self.geocoding = geocoding

        await recorder.attach(store: store)
        zones = (try? await zoneStore?.all()) ?? []
        await worker.start(paused: settings.uploadPaused)
        await refreshStats()
    }

    // MARK: Recording

    func captureContext() -> CaptureContext {
        CaptureContext(
            locationAuthorization: PlatformMapping.authorizationCode(location.authorization),
            locationAccuracy: location.authorization == .notDetermined ? nil : PlatformMapping.accuracyCode(location.accuracyAuthorization),
            motionAuthorization: settings.motionEnabled ? PlatformMapping.motionAuthorizationCode(MotionProvider.authorization) : nil,
            appState: isForeground ? "foreground" : "background",
            trackingProfile: effectiveProfile?.profile.rawValue)
    }

    @discardableResult
    func record(_ payload: EventPayload, occurredAt: Date = Date()) async -> RecordOutcome {
        let outcome = await recorder.record(EventDraft(occurredAt: occurredAt, payload: payload, context: captureContext()))
        if case .refused(let error) = outcome {
            log.error("Event refused: \(error.userMessage, privacy: .public)")
        }
        return outcome
    }

    /// Geocoding results become their own events; the original location event is never modified.
    private func recordGeocoded(_ draft: EventDraft) async {
        guard settings.collectionEnabled else { return }
        var draft = draft
        draft.context = captureContext()
        await recorder.record(draft)
    }

    private func didStore(_ event: TelemetryEvent) async {
        recentEvents.insert(RecentEvent(event: event), at: 0)
        if recentEvents.count > Self.recentEventsCapacity { recentEvents.removeLast(recentEvents.count - Self.recentEventsCapacity) }
        await worker?.wake(.newEvent)
        scheduleRefresh()
        guard settings.geocoding.enabled, let geocoding else { return }
        switch event.payload {
        case .locationSample(let p):
            await geocoding.consider(
                GeocodeCandidate(
                    eventId: event.id, eventType: event.type, occurredAt: event.occurredAt,
                    coordinate: Coordinate(latitude: p.latitude, longitude: p.longitude), horizontalAccuracyM: p.horizontalAccuracyM))
        case .locationVisit(let p):
            await geocoding.consider(
                GeocodeCandidate(
                    eventId: event.id, eventType: event.type, occurredAt: event.occurredAt,
                    coordinate: Coordinate(latitude: p.latitude, longitude: p.longitude), horizontalAccuracyM: p.horizontalAccuracyM))
        default:
            break
        }
    }

    // MARK: Status refresh

    /// Coalesces refreshes so bursts of events cause one database read.
    func scheduleRefresh() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            await self?.refreshStats()
            self?.refreshTask = nil
        }
    }

    func refreshStats() async {
        guard let store else { return }
        if let stats = try? await store.stats(destination: currentFingerprint) {
            queue = stats
            backlogBox.count = stats.sendableCount
        }
        if let c = try? await store.counters() { counters = c }
        if let l = try? await store.recentLog(limit: 50) { recentLog = l }
        await geocoding?.backlogChanged()
    }

    // MARK: Settings

    /// Applies a settings change and its side effects.
    func update(_ mutate: (inout AppSettings) -> Void) {
        let old = settings
        var new = settings
        mutate(&new)
        guard new != old else { return }
        settings = new
        settingsStore.save(new)
        Task { await settingsChanged(from: old, to: new) }
    }

    private func settingsChanged(from old: AppSettings, to new: AppSettings) async {
        if old.deviceLabel != new.deviceLabel { await recorder.setIdentity(identity) }
        if old.uploadPaused != new.uploadPaused { await worker?.setUserPaused(new.uploadPaused) }
        if old.storage != new.storage { await store?.setLimits(new.storage) }
        if old.geocoding != new.geocoding {
            await geocoding?.updateSettings(new.geocoding)
            if !new.geocoding.enabled { resolvedPlace = nil }
        }
        if old.adaptive != new.adaptive { adaptive.updateSettings(new.adaptive) }
        if old.locationFilter != new.locationFilter { filter = LocationFilter(settings: new.locationFilter) }
        if old.heartbeatIntervalS != new.heartbeatIntervalS {
            heartbeat = HeartbeatPolicy(intervalS: new.heartbeatIntervalS, lastAt: heartbeat.lastAt)
        }
        if old.preset != new.preset, new.collectionEnabled {
            if new.preset == .adaptive { adaptive.reset() }
            effectiveProfile = nil
        }
        if old.collectionEnabled != new.collectionEnabled || old.preset != new.preset || old.custom != new.custom
            || old.backgroundCollection != new.backgroundCollection || old.motionEnabled != new.motionEnabled
            || old.batteryEnabled != new.batteryEnabled || old.barometerEnabled != new.barometerEnabled || old.showsBackgroundLocationIndicator != new.showsBackgroundLocationIndicator
        {
            applyCollection()
            await reconcileZones()
        }
        if !old.collectionEnabled, new.collectionEnabled, new.lifecycleEnabled {
            await record(.appLifecycle(LifecyclePayload(transition: "collection_started")))
        }
        refreshCapabilities()
    }

    func resetInstallationId() async {
        installationId = settingsStore.resetInstallationId()
        await recorder.setIdentity(identity)
    }

    // MARK: Capabilities

    func refreshCapabilities() {
        let auth = location.authorization
        let servicesEnabled = true  // `CLLocationManager.locationServicesEnabled()` blocks the main thread; auth reflects it.
        var states: [Capability: CapabilityState] = [:]
        states[.location] =
            settings.collectionEnabled ? PlatformMapping.locationCapability(auth, servicesEnabled: servicesEnabled) : .availableDisabled
        if auth == .authorizedAlways || auth == .authorizedWhenInUse {
            states[.preciseLocation] =
                location.accuracyAuthorization == .fullAccuracy ? .enabled : .temporarilyUnavailable(reason: "Approximate location only.")
        } else {
            states[.preciseLocation] = PlatformMapping.locationCapability(auth, servicesEnabled: servicesEnabled)
        }
        states[.backgroundLocation] = PlatformMapping.backgroundLocationCapability(auth, wanted: settings.backgroundCollection)
        states[.significantChange] =
            LocationProvider.significantChangeAvailable
            ? (location.status.significantChangeRunning ? .enabled : .availableDisabled)
            : .unsupported(reason: "Not available on this device.")
        states[.visits] = location.status.visitsRunning ? .enabled : (auth == .authorizedAlways ? .availableDisabled : PlatformMapping.backgroundLocationCapability(auth, wanted: settings.backgroundCollection))
        states[.geozones] =
            !LocationProvider.regionMonitoringAvailable
            ? .unsupported(reason: "Region monitoring is not available on this device.")
            : zones.isEmpty ? .availableDisabled
            : (auth == .authorizedAlways ? .enabled : PlatformMapping.backgroundLocationCapability(auth, wanted: true))
        states[.motionActivity] = PlatformMapping.motionCapability(
            available: MotionProvider.activityAvailable, status: MotionProvider.authorization, wanted: settings.motionEnabled)
        states[.pedometer] =
            MotionProvider.pedometerAvailable
            ? PlatformMapping.motionCapability(available: true, status: MotionProvider.authorization, wanted: settings.pedometerEnabled)
            : .unsupported(reason: "Step counting is not available on this device.")
        states[.health] =
            !HealthProvider.isAvailable
            ? .unsupported(reason: "Health data is not available on this device.")
            : !settings.healthDailySummaryEnabled ? .availableDisabled
            : healthNeedsAuthorization ? .notDetermined : .enabled
        states[.barometer] =
            BarometerProvider.relativeAvailable
            ? PlatformMapping.motionCapability(
                available: true, status: BarometerProvider.authorization, wanted: settings.barometerEnabled)
            : .unsupported(reason: "This device has no barometer.")
        if settings.batteryEnabled {
            states[.battery] =
                deviceSnapshot?.batteryPercent == nil && settings.collectionEnabled
                ? .temporarilyUnavailable(reason: "Battery level is not reported (for example in the Simulator).") : .enabled
        } else {
            states[.battery] = .availableDisabled
        }
        states[.network] = settings.networkEnabled ? .enabled : .availableDisabled
        states[.wifiInfo] =
            !WiFiInfoProvider.isEntitled
            ? .unsupported(reason: "Requires the Access Wi-Fi Information entitlement (paid developer team).")
            : (settings.wifiEnabled ? .enabled : .availableDisabled)
        switch UIApplication.shared.backgroundRefreshStatus {
        case .available: states[.backgroundRefresh] = .enabled
        case .denied: states[.backgroundRefresh] = .denied
        case .restricted: states[.backgroundRefresh] = .restricted
        @unknown default: states[.backgroundRefresh] = .unsupported(reason: "Unknown")
        }
        states[.reverseGeocoding] = settings.geocoding.enabled ? .enabled : .availableDisabled
        capabilities = CapabilityMatrix(states: states)
    }

    // MARK: Data management

    /// Deletes queued events, delivery log, counters, geocoding cache, zones and the in-memory trail.
    func deleteAllLocalData() async {
        await worker?.suspend()
        do {
            try await store?.deleteAll()
            try await geocodeCache?.removeAll()
            try await zoneStore?.deleteAll()
        } catch {
            storeNotes.append("Delete failed: \(error.userMessage)")
        }
        await geocoding?.invalidate()
        await zoneMonitor.removeAll()
        zones = []
        zoneStatuses = [:]
        trail = []
        recentEvents = []
        lastLocation = nil
        lastLocationAt = nil
        resolvedPlace = nil
        await worker?.resumeExecution(.configurationChanged)
        await refreshStats()
    }

    // MARK: Demo data (UI tests only)

    private func seedDemoData() async {
        update {
            $0.endpoint = EndpointSettings(url: "https://pulse.example.invalid/api/v1/publish/evt.ios.device.telemetry.demo")
        }
        try? secretStore.write("Bearer pulse_demo1234_notarealsecret")
        resolveEndpoint()
        await recorder.setDestination(currentFingerprint)
        await worker?.configurationChanged()
        // A short walk through Vilnius old town (public landmarks, synthetic data) ending at Cathedral Square.
        let now = Date()
        let walk: [(Double, Double)] = [
            (54.6812, 25.2875), (54.6823, 25.2870), (54.6834, 25.2861), (54.6845, 25.2850), (54.6853, 25.2836),
            (54.6860, 25.2822), (54.6866, 25.2809), (54.6872, 25.2797),
        ]
        await record(.networkPath(NetworkPathPayload(status: "satisfied", interfaces: ["wifi"], isExpensive: false, isConstrained: false)),
                     occurredAt: now.addingTimeInterval(-600))
        networkPath = NetworkPathPayload(status: "satisfied", interfaces: ["wifi"], isExpensive: false, isConstrained: false)
        await record(.deviceBattery(BatteryPayload(levelPercent: 80, state: .charging)), occurredAt: now.addingTimeInterval(-540))
        await record(.motionActivity(MotionActivityPayload(activities: ["walking"], confidence: "high")), occurredAt: now.addingTimeInterval(-500))
        lastActivity = MotionProvider.ActivityReading(activities: ["walking"], confidence: "high", startDate: now.addingTimeInterval(-500))
        lastActivityAt = now.addingTimeInterval(-500)
        var last: LocationSamplePayload?
        var lastEventId: UUID?
        for (i, point) in walk.enumerated() {
            let at = now.addingTimeInterval(Double(i - walk.count) * 50)
            let sample = LocationSamplePayload(
                trigger: "standard", latitude: point.0, longitude: point.1, horizontalAccuracyM: 6, altitudeM: 112.4,
                verticalAccuracyM: 3, speedMps: 1.4, speedAccuracyMps: 0.4, courseDeg: 330, courseAccuracyDeg: 12)
            lastEventId = await recordReturningId(.locationSample(sample), occurredAt: at)
            trail.append(TrailPoint(coordinate: Coordinate(latitude: point.0, longitude: point.1), at: at, accuracyM: 6))
            last = sample
            lastLocationAt = at
        }
        lastLocation = last
        let pedometer = PedometerPayload(
            intervalStart: now.addingTimeInterval(-900), intervalEnd: now, steps: 812, distanceM: 604.2, floorsAscended: 1,
            floorsDescended: 0, dayStart: Calendar.current.startOfDay(for: now), stepsToday: 6_408, distanceTodayM: 4_871.5)
        await record(.motionPedometer(pedometer), occurredAt: now)
        stepsToday = 6_408
        stepsTodayAt = now
        let square = Coordinate(latitude: 54.6872, longitude: 25.2797)
        let place = GeocodedPlace(
            name: "Cathedral Square", fullAddress: "Katedros a., 01143 Vilnius, Lithuania", shortAddress: "Katedros a., Vilnius",
            locality: "Vilnius", localityWithContext: "Vilnius, Lithuania", region: "Lithuania", regionCode: "LT",
            timeZone: "Europe/Vilnius",
            nearbyPlaces: [
                NearbyPlace(name: "Vilnius Cathedral", category: "landmark", latitude: 54.68566, longitude: 25.28767, distanceM: 177),
                NearbyPlace(name: "Gediminas' Tower", category: "castle", latitude: 54.68668, longitude: 25.29073, distanceM: 202),
                NearbyPlace(name: "Palace of the Grand Dukes", category: "museum", latitude: 54.68562, longitude: 25.28890, distanceM: 213),
            ])
        if let lastEventId {
            await record(
                .locationGeocoded(GeocodedPayload(
                    originalEventId: lastEventId, originalEventType: "location.sample", originalOccurredAt: now.addingTimeInterval(-50),
                    sourceLatitude: square.latitude, sourceLongitude: square.longitude, sourceHorizontalAccuracyM: 6,
                    completedAt: now, provider: "apple.mapkit.reverse_geocoding", locale: "en_LT", cacheStatus: "miss",
                    place: place, resultCount: 1)),
                occurredAt: now)
            resolvedPlace = ResolvedPlace(
                place: place, geocodedCoordinate: square, fetchedAt: now, provider: "apple.mapkit.reverse_geocoding",
                fromCache: false, forEventId: lastEventId)
        }
    }

    /// Records an event and returns its id (demo seeding links a geocoded event to its location sample).
    private func recordReturningId(_ payload: EventPayload, occurredAt: Date) async -> UUID? {
        if case .stored(let event) = await record(payload, occurredAt: occurredAt) { return event.id }
        return nil
    }
}
