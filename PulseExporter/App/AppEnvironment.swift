import Foundation
import PulseExporterCore
import Synchronization
import UIKit

/// How the app was launched. UI tests pass `-ui-testing` to get an isolated, in-memory, network-free instance.
struct LaunchConfiguration {
    var uiTesting: Bool
    var skipOnboarding: Bool
    var seedDemoData: Bool

    static func current(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> LaunchConfiguration {
        LaunchConfiguration(
            uiTesting: arguments.contains("-ui-testing"),
            skipOnboarding: arguments.contains("-ui-skip-onboarding"),
            seedDemoData: arguments.contains("-ui-seed-data"))
    }
}

/// The endpoint the delivery worker should use right now, readable from any isolation.
nonisolated final class EndpointBox: Sendable {
    private let value = Mutex<EndpointResolution>(.notConfigured("No Pulse endpoint configured yet."))
    var resolution: EndpointResolution {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}

/// Pending-event count for the geocoder's "upload backlog first" rule, readable from any isolation.
nonisolated final class BacklogBox: Sendable {
    private let value = Mutex(0)
    var count: Int {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}

/// Transport used by UI tests: accepts everything, never touches the network.
nonisolated final class AcceptingTransport: PulseTransport {
    private let seq = Mutex<Int64>(0)
    func send(_ request: PreparedRequest, credential: Credential?) async -> TransportResult {
        let n = seq.withLock { $0 += 1; return $0 }
        let body = #"{"stream":"EVENTS","seq":\#(n),"id":"\#(request.headers["Idempotency-Key"] ?? "")","duplicate":false}"#
        return .success(TransportResponse(status: 201, headers: ["content-type": "application/json"], body: Data(body.utf8), latencyMs: 5))
    }
    func get(_ url: URL) async -> TransportResult {
        .success(TransportResponse(status: 200, body: Data(#"{"status":"ok"}"#.utf8), latencyMs: 5))
    }
}

extension ProducerInfo {
    @MainActor
    static func current() -> ProducerInfo {
        let info = Bundle.main.infoDictionary ?? [:]
        return ProducerInfo(
            appVersion: info["CFBundleShortVersionString"] as? String ?? "0",
            appBuild: info["CFBundleVersion"] as? String ?? "0",
            osName: UIDevice.current.systemName, osVersion: UIDevice.current.systemVersion,
            deviceCategory: PlatformMapping.deviceCategory(UIDevice.current.userInterfaceIdiom))
    }
}

nonisolated enum DiskSpace {
    /// Free space for "important" usage (what the system would free up for us), used for the low-disk guard.
    static func available() -> Int64? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}
