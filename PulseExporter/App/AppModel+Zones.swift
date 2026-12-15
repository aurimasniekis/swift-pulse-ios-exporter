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

    func deleteZone(_ id: UUID) async {
        try? await zoneStore?.delete(id: id)
        zones.removeAll { $0.id == id }
        await reconcileZones()
    }

    func handleZoneReport(_ report: GeozoneMonitor.Report) async {
        guard let zone = zones.first(where: { $0.monitorIdentifier == report.identifier }) else { return }
        if !report.problems.isEmpty {
            zoneStatuses[zone.id] = .invalid(report.problems.joined(separator: ", ").replacingOccurrences(of: "_", with: " "))
        }
        let result = ZoneTransitionDecider.apply(report.state, to: zone)
        if result.newState != zone.lastState {
            try? await zoneStore?.updateState(id: zone.id, state: result.newState, at: report.date)
            if let index = zones.firstIndex(where: { $0.id == zone.id }) {
                zones[index].lastState = result.newState
                zones[index].lastStateAt = report.date
            }
        }
        guard settings.collectionEnabled, let transition = result.transition else { return }
        if !isForeground { beginBackgroundDeliveryWindow() }
        await record(.zoneTransition(transition), occurredAt: report.date)
    }
}
