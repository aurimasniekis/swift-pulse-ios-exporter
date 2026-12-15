import Foundation
import Network
import PulseExporterCore
import Synchronization

/// `NWPathMonitor` wrapper. Reports a debounced path summary. "Satisfied" is a hint that a route exists, not proof that
/// the Pulse endpoint is reachable.
@MainActor
final class NetworkPathProvider {
    private var monitor: NWPathMonitor?
    private var debounce: Task<Void, Never>?
    private(set) var current: NetworkPathPayload?
    /// Readable from any isolation (the delivery worker and geocoder ask before each attempt).
    nonisolated let isSatisfied = Mutex(true)
    nonisolated var isAvailable: Bool { isSatisfied.withLock { $0 } }

    var onChange: ((NetworkPathPayload) -> Void)?

    func start() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let summary = Self.summary(path)
            Task { @MainActor in self?.received(summary) }
        }
        monitor.start(queue: DispatchQueue(label: "pulse-exporter.network-path"))
        self.monitor = monitor
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        debounce?.cancel()
    }

    private func received(_ summary: NetworkPathPayload) {
        isSatisfied.withLock { $0 = summary.isSatisfied }
        debounce?.cancel()
        debounce = Task { [weak self] in
            // Paths flap during Wi-Fi ↔ cellular hand-over; record the settled state only.
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            if self.current != summary {
                self.current = summary
                self.onChange?(summary)
            }
        }
    }

    nonisolated static func summary(_ path: NWPath) -> NetworkPathPayload {
        let status: String =
            switch path.status {
            case .satisfied: "satisfied"
            case .unsatisfied: "unsatisfied"
            case .requiresConnection: "requires_connection"
            @unknown default: "unknown"
            }
        var interfaces: [String] = []
        if path.usesInterfaceType(.wifi) { interfaces.append("wifi") }
        if path.usesInterfaceType(.cellular) { interfaces.append("cellular") }
        if path.usesInterfaceType(.wiredEthernet) { interfaces.append("wired") }
        if path.usesInterfaceType(.loopback) { interfaces.append("loopback") }
        if path.usesInterfaceType(.other) { interfaces.append("other") }
        return NetworkPathPayload(
            status: status, interfaces: interfaces, isExpensive: path.isExpensive, isConstrained: path.isConstrained,
            supportsIPv4: path.supportsIPv4, supportsIPv6: path.supportsIPv6)
    }
}
