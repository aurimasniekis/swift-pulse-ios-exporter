import CoreLocation
import CoreMotion
import Foundation
import PulseExporterCore
import UIKit

/// Sensor wiring: providers → filters/policies → recorder.
extension AppModel {
    func wireProviders() {
        location.onLocations = { [weak self] locations, trigger in
            Task { await self?.handleLocations(locations, trigger: trigger) }
        }
        location.onVisit = { [weak self] visit in
            Task { await self?.handleVisit(visit) }
        }
        location.onAuthorizationChange = { [weak self] status, accuracy in
            Task { await self?.handleAuthorizationChange(status, accuracy) }
        }
        location.onError = { [weak self] message in self?.locationError = message }
        motion.onActivity = { [weak self] reading in
            Task { await self?.handleActivity(reading) }
        }
        device.onChange = { [weak self] change, snapshot in
            Task { await self?.handleDeviceChange(change, snapshot) }
        }
        network.onChange = { [weak self] path in
            Task { await self?.handleNetworkChange(path) }
        }
        adaptive.onDecision = { [weak self] decision in
            Task { await self?.handleProfileDecision(decision) }
        }
        lastAuthorization = location.authorization
        lastAccuracy = location.accuracyAuthorization
        lastMotionAuthorization = PlatformMapping.motionAuthorizationCode(MotionProvider.authorization)
    }

    /// The tracking profile for the configured preset (adaptive decides dynamically).
    var configuredProfile: EffectiveProfile {
        switch settings.preset {
        case .adaptive: adaptive.current ?? EffectiveProfile(.balanced)
        case .lowPower: EffectiveProfile(.lowPower)
        case .balanced: EffectiveProfile(.balanced)
        case .highAccuracy: EffectiveProfile(.highAccuracy)
        case .custom: EffectiveProfile(.custom)
        }
    }

    /// Starts/stops providers to match settings, permissions and foreground state.
    func applyCollection() {
        guard settings.collectionEnabled else {
            location.stopAll()
            motion.stop()
            barometer.stop()
            device.stop()
            effectiveProfile = nil
            return
        }
        device.start(battery: settings.batteryEnabled)
        deviceSnapshot = device.snapshot
        feedAdaptiveFromDevice(device.snapshot)
        if settings.motionEnabled, MotionProvider.activityAvailable { motion.start() } else { motion.stop() }
        if settings.barometerEnabled, BarometerProvider.relativeAvailable { barometer.start() } else { barometer.stop() }
        adaptive.update { $0.motionAvailable = settings.motionEnabled && MotionProvider.activityAvailable && MotionProvider.authorization == .authorized }
        let profile = configuredProfile
        if effectiveProfile != profile {
            let previous = effectiveProfile
            effectiveProfile = profile
            if settings.preset != .adaptive {
                profileReason = "Fixed preset"
                Task { await recordManualProfile(from: previous, to: profile) }
            }
        }
        applyLocationSettings()
    }

    func applyLocationSettings() {
        guard settings.collectionEnabled else { return }
        let profile = effectiveProfile ?? configuredProfile
        let backgroundAllowed = settings.backgroundCollection && location.authorization == .authorizedAlways
        let locationSettings = LocationSettings.forProfile(
            profile.profile, activity: profile.activityHint, backgroundAllowed: backgroundAllowed, custom: settings.custom)
        location.apply(
            locationSettings, collecting: true, inForeground: isForeground, backgroundEnabled: settings.backgroundCollection,
            showsIndicator: settings.showsBackgroundLocationIndicator)
        refreshCapabilities()
    }

    // MARK: Handlers

    func handleLocations(_ locations: [CLLocation], trigger: String) async {
        guard settings.collectionEnabled else { return }
        if !isForeground { beginBackgroundDeliveryWindow() }
        for loc in locations {
            let reading = PlatformMapping.reading(loc, trigger: trigger)
            if reading.horizontalAccuracyM >= 0 { adaptive.noteLocation(reading) }
            guard case .accept = filter.evaluate(reading) else {
                // Thinned out for recording, but still good evidence for zones.
                await evaluateZones(with: reading.coordinate, accuracyM: reading.horizontalAccuracyM, at: loc.timestamp)
                continue
            }
            let cached = settings.geocoding.enabled ? await geocoding?.cachedAddress(for: reading.coordinate) : nil
            var payload = PlatformMapping.sample(loc, trigger: trigger, cachedAddress: cached)
            if settings.barometerEnabled { payload.barometer = barometer.attachment(for: loc.timestamp) }
            lastLocation = payload
            lastLocationAt = loc.timestamp
            trail.append(TrailPoint(coordinate: reading.coordinate, at: loc.timestamp, accuracyM: loc.horizontalAccuracy))
            if trail.count > Self.trailCapacity { trail.removeFirst(trail.count - Self.trailCapacity) }
            await record(.locationSample(payload), occurredAt: loc.timestamp)
            await evaluateZones(with: reading.coordinate, accuracyM: reading.horizontalAccuracyM, at: loc.timestamp)
        }
        await maybeHeartbeat(trigger: "location")
    }

    func handleVisit(_ visit: CLVisit) async {
        guard settings.collectionEnabled else { return }
        if !isForeground { beginBackgroundDeliveryWindow() }
        let payload = PlatformMapping.visit(visit)
        adaptive.update { $0.visitOpen = payload.departedAt == nil }
        await record(.locationVisit(payload), occurredAt: PlatformMapping.visitOccurredAt(visit, deliveredAt: Date()))
        await refreshActivityAfterWake()
    }

    func handleActivity(_ reading: MotionProvider.ActivityReading) async {
        let now = Date()
        lastActivity = reading
        lastActivityAt = now
        adaptive.noteActivity(reading, observedAt: now)
        guard settings.collectionEnabled, settings.motionEnabled else { return }
        await record(.motionActivity(MotionActivityPayload(activities: reading.activities, confidence: reading.confidence)), occurredAt: reading.startDate)
    }

    /// After a significant-change or visit wake the app may have been suspended for a long time: ask Core Motion
    /// what happened recently so adaptive mode can react without waiting for fresh samples.
    func refreshActivityAfterWake() async {
        guard settings.preset == .adaptive, settings.motionEnabled else { return }
        if let reading = await motion.latestActivity(since: Date().addingTimeInterval(-600)) {
            adaptive.noteActivity(reading, observedAt: Date())
        }
    }

    func handleDeviceChange(_ change: DeviceStateProvider.Change, _ snapshot: DeviceStateProvider.Snapshot) async {
        deviceSnapshot = snapshot
        feedAdaptiveFromDevice(snapshot)
        guard settings.collectionEnabled else { return }
        switch change {
        case .battery:
            guard settings.batteryEnabled else { return }
            var unavailable: UnavailableReasons?
            if snapshot.batteryPercent == nil { unavailable = ["level_percent": "not_reported"] }
            await record(.deviceBattery(BatteryPayload(levelPercent: snapshot.batteryPercent, state: snapshot.chargeState, unavailable: unavailable)))
        case .powerMode:
            await record(.devicePowerMode(PowerModePayload(lowPowerModeEnabled: snapshot.lowPowerMode)))
        case .thermal:
            await record(.deviceThermal(ThermalPayload(state: snapshot.thermal)))
        }
    }

    func feedAdaptiveFromDevice(_ snapshot: DeviceStateProvider.Snapshot) {
        adaptive.update {
            $0.chargeState = snapshot.chargeState == .unknown ? nil : Observed(snapshot.chargeState, at: snapshot.observedAt)
            $0.batteryPercent = snapshot.batteryPercent.map { Observed($0, at: snapshot.observedAt) }
            $0.lowPowerMode = snapshot.lowPowerMode
            $0.thermal = snapshot.thermal
        }
    }

    func handleNetworkChange(_ path: NetworkPathPayload) async {
        networkPath = path
        await worker?.wake(.networkChanged(available: path.isSatisfied))
        await geocoding?.networkChanged(available: path.isSatisfied)
        guard settings.collectionEnabled, settings.networkEnabled else { return }
        await record(.networkPath(path))
    }

    func handleAuthorizationChange(_ status: CLAuthorizationStatus, _ accuracy: CLAccuracyAuthorization) async {
        let previous = lastAuthorization
        let previousAccuracy = lastAccuracy
        lastAuthorization = status
        lastAccuracy = accuracy
        if settings.collectionEnabled {
            if let previous, previous != status {
                await record(
                    .permissionChanged(
                        PermissionChangedPayload(
                            permission: "location", previous: PlatformMapping.authorizationCode(previous),
                            current: PlatformMapping.authorizationCode(status))))
            }
            if let previousAccuracy, previousAccuracy != accuracy, status != .notDetermined {
                await record(
                    .permissionChanged(
                        PermissionChangedPayload(
                            permission: "location_accuracy", previous: PlatformMapping.accuracyCode(previousAccuracy),
                            current: PlatformMapping.accuracyCode(accuracy))))
            }
        }
        applyCollection()
        await reconcileZones()
        refreshCapabilities()
    }

    /// Motion permission has no change callback; it is re-checked on foreground.
    func checkMotionAuthorizationChange() async {
        let current = PlatformMapping.motionAuthorizationCode(MotionProvider.authorization)
        defer { lastMotionAuthorization = current }
        guard settings.collectionEnabled, settings.motionEnabled, let previous = lastMotionAuthorization, previous != current else { return }
        await record(.permissionChanged(PermissionChangedPayload(permission: "motion", previous: previous, current: current)))
        applyCollection()
    }

    // MARK: Adaptive mode

    func handleProfileDecision(_ decision: ProfileDecision) async {
        guard settings.preset == .adaptive, settings.collectionEnabled else { return }
        effectiveProfile = decision.to
        profileReason = decision.reason
        applyLocationSettings()
        await record(
            .trackingProfileChanged(
                ProfileChangedPayload(
                    mode: settings.preset.rawValue, from: decision.from?.profile.rawValue, to: decision.to.profile.rawValue,
                    rule: decision.rule.rawValue, reason: decision.reason, inputs: decision.snapshot)),
            occurredAt: decision.decidedAt)
    }

    private func recordManualProfile(from: EffectiveProfile?, to: EffectiveProfile) async {
        guard settings.collectionEnabled else { return }
        await record(
            .trackingProfileChanged(
                ProfileChangedPayload(
                    mode: settings.preset.rawValue, from: from?.profile.rawValue, to: to.profile.rawValue, rule: "manual",
                    reason: "Preset selected: \(settings.preset.title)", inputs: PolicyInputsSnapshot(adaptive.inputs, drivingSource: nil))))
    }

    // MARK: Heartbeat, pedometer, Wi-Fi

    /// Opportunistic: only when the app is already running. Suspended periods are never back-filled.
    func maybeHeartbeat(trigger: String) async {
        guard settings.collectionEnabled, settings.heartbeatEnabled, heartbeat.takeIfDue(now: Date()) else { return }
        let now = Date()
        let snapshot = device.refresh()
        deviceSnapshot = snapshot
        let lastLoc = lastLocation.flatMap { loc in
            lastLocationAt.map {
                AttachedLocation(
                    latitude: loc.latitude, longitude: loc.longitude, horizontalAccuracyM: loc.horizontalAccuracyM,
                    observedAt: $0, ageS: max(0, now.timeIntervalSince($0)).rounded())
            }
        }
        let lastAct = lastActivity.flatMap { act in
            lastActivityAt.map {
                AttachedActivity(activities: act.activities, confidence: act.confidence, observedAt: $0, ageS: max(0, now.timeIntervalSince($0)).rounded())
            }
        }
        await record(
            .deviceHeartbeat(
                HeartbeatPayload(
                    trigger: trigger, batteryLevelPercent: settings.batteryEnabled ? snapshot.batteryPercent : nil,
                    batteryState: settings.batteryEnabled ? snapshot.chargeState : nil, lowPowerModeEnabled: snapshot.lowPowerMode,
                    thermalState: snapshot.thermal, networkStatus: networkPath?.status, lastLocation: lastLoc,
                    lastActivity: settings.motionEnabled ? lastAct : nil, pendingEvents: queue.pendingCount,
                    collectionEnabled: settings.collectionEnabled, uploadEnabled: !settings.uploadPaused)))
        // Step summaries follow the heartbeat cadence, so they keep coming while background tracking keeps the
        // app running (not only on foreground and background refresh). The Health summary is checked too; it only
        // does work once per day.
        await recordPedometerSummary()
        await syncHealthIfDue()
    }

    /// Step summary for the interval since the previous summary ended (the first one covers the last hour; Core
    /// Motion keeps 7 days). Made on foreground, background refresh and with each heartbeat; intervals never overlap
    /// and the next one only advances once this event is safely recorded.
    func recordPedometerSummary() async {
        guard settings.collectionEnabled, settings.pedometerEnabled, !pedometerSummaryInFlight else { return }
        pedometerSummaryInFlight = true
        defer { pedometerSummaryInFlight = false }
        let key = "pedometer.lastEnd"
        let end = Date()
        let start = (UserDefaults.standard.object(forKey: key) as? Date).map { max($0, end.addingTimeInterval(-7 * 86400)) }
            ?? end.addingTimeInterval(-3600)
        guard end.timeIntervalSince(start) >= 300, let summary = await motion.pedometerSummary(from: start, to: end) else { return }
        let dayStart = Calendar.current.startOfDay(for: end)
        let today = await motion.pedometerSummary(from: dayStart, to: end)
        if let today {
            stepsToday = today.steps
            stepsTodayAt = end
        }
        var unavailable: UnavailableReasons = [:]
        if summary.distanceM == nil { unavailable["distance_m"] = "not_available" }
        if summary.floorsAscended == nil { unavailable["floors"] = "not_available" }
        let outcome = await record(
            .motionPedometer(
                PedometerPayload(
                    intervalStart: start, intervalEnd: end, steps: summary.steps, distanceM: summary.distanceM.map(Self.centimetres),
                    floorsAscended: summary.floorsAscended, floorsDescended: summary.floorsDescended,
                    dayStart: today == nil ? nil : dayStart, stepsToday: today?.steps, distanceTodayM: today?.distanceM.map(Self.centimetres),
                    floorsAscendedToday: today?.floorsAscended, floorsDescendedToday: today?.floorsDescended,
                    unavailable: unavailable.isEmpty ? nil : unavailable)),
            occurredAt: end)
        switch outcome {
        case .stored, .buffered: UserDefaults.standard.set(end, forKey: key)
        case .refused: break  // keep the old start so these steps are included in the next summary
        }
    }

    /// Distances to 0.01 m: Core Motion's estimate is nowhere near that precise.
    nonisolated static func centimetres(_ metres: Double) -> Double { (metres * 100).rounded() / 100 }

    /// Updates the dashboard's "Steps today" without recording an event.
    func refreshStepsToday() async {
        guard settings.pedometerEnabled else {
            stepsToday = nil
            return
        }
        let now = Date()
        if let today = await motion.pedometerSummary(from: Calendar.current.startOfDay(for: now), to: now) {
            stepsToday = today.steps
            stepsTodayAt = now
        }
    }

    func recordWiFiIfEnabled() async {
        guard settings.collectionEnabled, settings.wifiEnabled, WiFiInfoProvider.isEntitled else { return }
        await record(.wifiCurrent(await WiFiInfoProvider.current()))
    }

    // MARK: Permissions (progressive)

    func requestLocationPermission(always: Bool) {
        switch location.authorization {
        case .notDetermined:
            location.requestWhenInUse()
        case .authorizedWhenInUse where always:
            location.requestAlways()
        default:
            break
        }
    }

    /// Core Motion has no explicit request API: starting updates triggers the system prompt.
    func requestMotionPermission() {
        guard MotionProvider.activityAvailable else { return }
        motion.start()
        if !settings.collectionEnabled || !settings.motionEnabled {
            Task {
                try? await Task.sleep(for: .seconds(1))
                if !self.settings.motionEnabled || !self.settings.collectionEnabled { self.motion.stop() }
            }
        }
    }

    func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}
