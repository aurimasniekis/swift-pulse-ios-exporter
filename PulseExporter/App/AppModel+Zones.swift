import CoreLocation
import Foundation
import PulseExporterCore

/// Geozones: persisted in Core Data, monitored with `CLMonitor`, reconciled on every relevant change.
extension AppModel {
    var zoneCapability: ZoneMonitoringCapability {
        let auth = location.authorization
        return ZoneMonitoringCapability(
            supported: LocationProvider.regionMonitoringAvailable, authorizedAlways: auth == .authorizedAlways,
            authorizedWhenInUse: auth == .authorizedWhenInUse)
    }

    /// Brings `CLMonitor` registrations in line with stored zones. Zones are only monitored while collecting.
    func reconcileZones() async {
        let desired = settings.collectionEnabled ? zones : []
        // A named CLMonitor is persistent system state that outlives the process; open it only when there is
        // something to monitor (observed on device: keeping it open with no zones kept a location indicator).
        if !desired.isEmpty {
            await zoneMonitor.start { [weak self] report in
                await self?.handleZoneReport(report)
            }
        }
        let registered = await zoneMonitor.registered()
        let plan = ZoneReconciler.plan(zones: desired, registered: registered, capability: zoneCapability)
        await zoneMonitor.apply(plan)
        var statuses = plan.statuses
        if !settings.collectionEnabled {
            for zone in zones { statuses[zone.id] = .disabled }
        }
        zoneStatuses = statuses
        refreshCapabilities()
    }

    /// Creates or updates a zone. Changing geometry re-registers it and resets its state to unknown, so the next
    /// determination is a baseline rather than a synthetic entry/exit.
    func saveZone(_ zone: Geozone) async -> [Geozone.ValidationError] {
        let problems = zone.validate()
        guard problems.isEmpty else { return problems }
        var zone = zone
        if let existing = zones.first(where: { $0.id == zone.id }),
            existing.latitude != zone.latitude || existing.longitude != zone.longitude || existing.radiusM != zone.radiusM
        {
            zone.lastState = .unknown
            zone.lastStateAt = nil
        }
        do {
            try await zoneStore?.upsert(zone)
        } catch {
            storeNotes.append("Saving zone failed: \(error.userMessage)")
            return []
        }
        if let index = zones.firstIndex(where: { $0.id == zone.id }) { zones[index] = zone } else { zones.append(zone) }
        await reconcileZones()
        return []
    }

    /// A suggested name for a zone placed on the map: the place's name or short address from Apple Maps. Only when
    /// reverse geocoding is on, because that is where the user agreed to send coordinates to Apple. Nil otherwise or
    /// on failure; the name always stays editable.
    func suggestedZoneName(at coordinate: Coordinate) async -> String? {
        guard settings.geocoding.enabled, settings.geocoding.privacyAcknowledged else { return nil }
        guard let places = try? await MapKitReverseGeocoder().reverseGeocode(coordinate, locale: settings.geocoding.locale),
            let place = places.first
        else { return nil }
        return place.name ?? place.shortAddress
    }

    func deleteZone(_ id: UUID) async {
        try? await zoneStore?.delete(id: id)
        zones.removeAll { $0.id == id }
        await reconcileZones()
    }

    /// A determination from iOS region monitoring. It can arrive late (observed on device: an exit reported 26
    /// minutes after the app's own fixes were kilometres away), so it is checked against what the app knows.
    func handleZoneReport(_ report: GeozoneMonitor.Report) async {
        guard let zone = zones.first(where: { $0.monitorIdentifier == report.identifier }) else { return }
        if !report.problems.isEmpty {
            zoneStatuses[zone.id] = .invalid(report.problems.joined(separator: ", ").replacingOccurrences(of: "_", with: " "))
        }
        // Older than the state the app already holds (e.g. set from a fix meanwhile): nothing new.
        if let at = zone.lastStateAt, report.date < at, report.state != zone.lastState { return }
        // A fresh, clear fix that says otherwise wins over a lagging monitor.
        if let fix = lastZoneFix, Date().timeIntervalSince(fix.at) <= ZoneFixClassifier.freshness {
            let fixState = ZoneFixClassifier.classify(zone, fix: fix.coordinate, accuracyM: fix.accuracyM).state
            guard ZoneFixClassifier.acceptsMonitorReport(report.state, recentFix: fixState) else { return }
        }
        await applyZoneState(zone.id, report.state, at: report.date, evidence: .monitor)
    }

    /// Judges every enabled zone against a location fix. Only clear fixes decide (see `ZoneFixClassifier`), so
    /// transitions are reported as soon as the app sees them instead of waiting for region monitoring.
    func evaluateZones(with coordinate: Coordinate, accuracyM: Double, at date: Date) async {
        guard settings.collectionEnabled, accuracyM >= 0, accuracyM <= ZoneFixClassifier.maxAccuracyM else { return }
        if lastZoneFix.map({ date >= $0.at }) ?? true { lastZoneFix = (coordinate, accuracyM, date) }
        for id in zones.filter(\.enabled).map(\.id) {
            // Re-read each time: applying a state awaits, and the zone list may change meanwhile.
            guard let zone = zones.first(where: { $0.id == id }) else { continue }
            let (state, distance) = ZoneFixClassifier.classify(zone, fix: coordinate, accuracyM: accuracyM)
            guard state != .unknown, state != zone.lastState else { continue }
            if let at = zone.lastStateAt, date < at { continue }  // an older fix never overrides a newer state
            await applyZoneState(id, state, at: date, evidence: .location(distanceM: distance, accuracyM: accuracyM))
        }
    }

    /// Names of enabled zones that clearly contain the coordinate (for `location.geocoded`).
    func zoneNames(containing coordinate: Coordinate, accuracyM: Double) -> [String] {
        guard settings.collectionEnabled else { return [] }
        return zones.filter(\.enabled)
            .filter { ZoneFixClassifier.classify($0, fix: coordinate, accuracyM: accuracyM).state == .inside }
            .map(\.name)
    }

    private func applyZoneState(_ id: UUID, _ state: ZoneState, at date: Date, evidence: ZoneEvidence) async {
        guard let zone = zones.first(where: { $0.id == id }) else { return }
        let result = ZoneTransitionDecider.apply(state, to: zone, evidence: evidence)
        if result.newState != zone.lastState {
            if let index = zones.firstIndex(where: { $0.id == id }) {
                zones[index].lastState = result.newState
                zones[index].lastStateAt = date
            }
            try? await zoneStore?.updateState(id: id, state: result.newState, at: date)
        }
        guard settings.collectionEnabled, let transition = result.transition else { return }
        if !isForeground { beginBackgroundDeliveryWindow() }
        await record(.zoneTransition(transition), occurredAt: date)
    }
}
