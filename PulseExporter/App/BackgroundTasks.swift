import BackgroundTasks
import Foundation
import OSLog
import PulseExporterCore

/// `BGTaskScheduler` integration. iOS decides when (and whether) these run; they are best effort.
/// - refresh: short opportunistic drain + heartbeat.
/// - processing: longer drain of a large backlog, only with network connectivity (often while charging).
enum BackgroundTasks {
    static var refreshID: String { (Bundle.main.bundleIdentifier ?? "PulseExporter") + ".refresh" }
    static var processingID: String { (Bundle.main.bundleIdentifier ?? "PulseExporter") + ".processing" }
    private static let log = Logger(subsystem: LogSubsystem.name, category: "background")

    /// Must be called before the app finishes launching.
    static func register(model: @escaping @MainActor () -> AppModel?) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshID, using: .main) { task in
            MainActor.assumeIsolated { handle(task, budget: .seconds(25), model: model()) }
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: processingID, using: .main) { task in
            MainActor.assumeIsolated { handle(task, budget: .seconds(240), model: model()) }
        }
    }

    @MainActor
    private static func handle(_ task: BGTask, budget: Duration, model: AppModel?) {
        guard let model else {
            task.setTaskCompleted(success: false)
            return
        }
        let work = Task { @MainActor in
            let success = await model.performBackgroundWork(budget: budget)
            task.setTaskCompleted(success: success)
        }
        // Called on a system queue, not the main thread.
        task.expirationHandler = { @Sendable in
            work.cancel()
            Task { @MainActor in await model.worker?.suspend() }
        }
    }

    static func scheduleAll(hasBacklog: Bool) {
        let refresh = BGAppRefreshTaskRequest(identifier: refreshID)
        refresh.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        submit(refresh)
        if hasBacklog {
            let processing = BGProcessingTaskRequest(identifier: processingID)
            processing.requiresNetworkConnectivity = true
            processing.requiresExternalPower = false
            submit(processing)
        }
    }

    private static func submit(_ request: BGTaskRequest) {
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Expected in the Simulator and when Background App Refresh is off; never fatal.
            log.info("Background task not scheduled (\(request.identifier, privacy: .public)): \(error.localizedDescription, privacy: .public)")
        }
    }
}
