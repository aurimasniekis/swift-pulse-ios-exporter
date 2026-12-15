import Foundation
import PulseExporterCore
import UIKit

/// Battery, Low Power Mode and thermal state. Battery monitoring is enabled only while collecting.
@MainActor
final class DeviceStateProvider {
    struct Snapshot: Equatable {
        var batteryPercent: Double?
        var chargeState: ChargeState
        var lowPowerMode: Bool
        var thermal: ThermalLevel
        var observedAt: Date
    }

    enum Change { case battery, powerMode, thermal }

    private var observers: [any NSObjectProtocol] = []
    private(set) var snapshot: Snapshot
    /// Last battery values that produced an event; deltas are measured against these.
    private var recordedBattery: (percent: Double?, state: ChargeState)?
    var onChange: ((Change, Snapshot) -> Void)?

    init() {
        snapshot = Snapshot(
            batteryPercent: nil, chargeState: .unknown, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            thermal: PlatformMapping.thermal(ProcessInfo.processInfo.thermalState), observedAt: Date())
    }

    func start(battery: Bool) {
        stop()
        UIDevice.current.isBatteryMonitoringEnabled = battery
        refresh()
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, _ change: Change) {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.changed(change) }
                })
        }
        if battery {
            observe(UIDevice.batteryLevelDidChangeNotification, .battery)
            observe(UIDevice.batteryStateDidChangeNotification, .battery)
        }
        observe(.NSProcessInfoPowerStateDidChange, .powerMode)
        observe(ProcessInfo.thermalStateDidChangeNotification, .thermal)
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        UIDevice.current.isBatteryMonitoringEnabled = false
    }

    @discardableResult
    func refresh() -> Snapshot {
        let device = UIDevice.current
        snapshot = Snapshot(
            batteryPercent: device.isBatteryMonitoringEnabled ? PlatformMapping.batteryPercent(device.batteryLevel) : nil,
            chargeState: device.isBatteryMonitoringEnabled ? PlatformMapping.chargeState(device.batteryState) : .unknown,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            thermal: PlatformMapping.thermal(ProcessInfo.processInfo.thermalState), observedAt: Date())
        return snapshot
    }

    private func changed(_ change: Change) {
        let before = snapshot
        let now = refresh()
        switch change {
        case .battery:
            // Level notifications arrive in 1 % (or coarser) steps; record state changes and every 5 points.
            if let recorded = recordedBattery, recorded.state == now.chargeState,
                let a = recorded.percent, let b = now.batteryPercent, abs(a - b) < 5
            {
                return
            }
            recordedBattery = (now.batteryPercent, now.chargeState)
        case .powerMode:
            guard now.lowPowerMode != before.lowPowerMode else { return }
        case .thermal:
            guard now.thermal != before.thermal else { return }
        }
        onChange?(change, now)
    }
}
