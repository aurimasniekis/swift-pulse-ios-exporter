import CoreLocation
import Foundation
import OSLog
import PulseExporterCore

/// Wraps one named `CLMonitor`. Conditions persist across launches inside Core Location, so the app reconciles its own
/// zone list against `identifiers` instead of re-adding blindly. Events can relaunch the app in the background;
/// the monitor must then be re-created with the same name early in launch.
actor GeozoneMonitor {
    /// CoreLocation requires an alphanumeric name, and a name may be opened only once per process (it raises an
    /// exception otherwise). Hence one shared instance.
    static let monitorName = "PulseGeozones"
    static let shared = GeozoneMonitor()

    struct Report: Sendable {
        var identifier: String
        var state: ZoneState
        var date: Date
        /// Diagnostic flags Core Location attached to the event (e.g. `authorization_denied`).
        var problems: [String]
    }

    private var monitor: CLMonitor?
    private var eventsTask: Task<Void, Never>?
    private var handler: (@Sendable (Report) async -> Void)?

    private init() {}
    private let log = Logger(subsystem: LogSubsystem.name, category: "geozones")

    /// Opens the monitor on first use; later calls only replace the event handler.
    func start(onEvent: @escaping @Sendable (Report) async -> Void) async {
        handler = onEvent
        guard monitor == nil else { return }
        let monitor = await CLMonitor(Self.monitorName)
        self.monitor = monitor
        let events = await monitor.events
        eventsTask = Task {
            do {
                for try await event in events {
                    await self.handler?(Self.report(event))
                }
            } catch {
                // Events end when the monitor is torn down; nothing to recover.
            }
        }
    }

    func registered() async -> [RegisteredZoneCondition] {
        guard let monitor else { return [] }
        var out: [RegisteredZoneCondition] = []
        for id in await monitor.identifiers {
            guard let record = await monitor.record(for: id),
                let circle = record.condition as? CLMonitor.CircularGeographicCondition
            else {
                // Unknown condition type registered under our monitor: report it so it gets removed.
                out.append(RegisteredZoneCondition(identifier: id, latitude: 0, longitude: 0, radiusM: 0))
                continue
            }
            out.append(
                RegisteredZoneCondition(
                    identifier: id, latitude: circle.center.latitude, longitude: circle.center.longitude,
                    radiusM: circle.radius))
        }
        return out
    }

    /// Current state Core Location believes for a condition (used to seed the stored state without a transition).
    func state(for identifier: String) async -> ZoneState {
        guard let monitor, let record = await monitor.record(for: identifier) else { return .unknown }
        return Self.zoneState(record.lastEvent.state)
    }

    func apply(_ plan: ZoneReconciliationPlan) async {
        guard let monitor else { return }
        for id in plan.remove { await monitor.remove(id) }
        for zone in plan.add {
            let condition = CLMonitor.CircularGeographicCondition(
                center: CLLocationCoordinate2D(latitude: zone.latitude, longitude: zone.longitude), radius: zone.radiusM)
            // No assumed state: the first determination is a baseline, never a synthetic entry/exit.
            await monitor.add(condition, identifier: zone.monitorIdentifier)
        }
        log.info("Geozones reconciled: +\(plan.add.count) -\(plan.remove.count)")
    }

    func removeAll() async {
        guard let monitor else { return }
        for id in await monitor.identifiers { await monitor.remove(id) }
    }

    static func zoneState(_ state: CLMonitor.Event.State) -> ZoneState {
        switch state {
        case .satisfied: .inside
        case .unsatisfied: .outside
        default: .unknown
        }
    }

    private static func report(_ event: CLMonitor.Event) -> Report {
        var problems: [String] = []
        if event.authorizationDenied { problems.append("authorization_denied") }
        if event.authorizationDeniedGlobally { problems.append("location_services_off") }
        if event.authorizationRestricted { problems.append("authorization_restricted") }
        if event.insufficientlyInUse { problems.append("insufficiently_in_use") }
        if event.accuracyLimited { problems.append("accuracy_limited") }
        if event.conditionUnsupported { problems.append("condition_unsupported") }
        if event.conditionLimitExceeded { problems.append("condition_limit_exceeded") }
        if event.persistenceUnavailable { problems.append("persistence_unavailable") }
        if event.serviceSessionRequired { problems.append("service_session_required") }
        return Report(identifier: event.identifier, state: zoneState(event.state), date: event.date, problems: problems)
    }
}
