import Foundation
import PulseExporterCore
import SwiftUI
import UIKit

/// Foreground/background transitions and background execution windows.
extension AppModel {
    func scenePhaseChanged(_ phase: ScenePhase) async {
        switch phase {
        case .active:
            let wasBackground = !isForeground
            isForeground = true
            endBackgroundDeliveryWindow()
            await worker?.resumeExecution(.foreground)
            await openStorage()  // no-op when open; retries after a locked launch
            applyCollection()
            await checkMotionAuthorizationChange()
            refreshCapabilities()
            if wasBackground, settings.collectionEnabled, settings.lifecycleEnabled {
                await record(.appLifecycle(LifecyclePayload(transition: "foreground")))
            }
            location.requestOneShot()
            await recordPedometerSummary()
            await refreshStepsToday()
            await syncHealthIfDue()
            await recordWiFiIfEnabled()
            await maybeHeartbeat(trigger: "foreground")
            await refreshStats()
        case .background:
            guard isForeground else { return }
            isForeground = false
            if settings.collectionEnabled, settings.lifecycleEnabled {
                await record(.appLifecycle(LifecyclePayload(transition: "background")))
            }
            applyLocationSettings()
            BackgroundTasks.scheduleAll(hasBacklog: queue.sendableCount > 0)
            beginBackgroundDeliveryWindow()
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    /// Lets the worker finish what it is doing when the app moves to (or is woken in) the background. When iOS is
    /// about to suspend the app, the in-flight request is cancelled cleanly; the event stays queued unchanged.
    func beginBackgroundDeliveryWindow() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "pulse-delivery") { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let keepRunning = self.location.status.backgroundUpdatesAllowed
                Task {
                    if !keepRunning { await self.worker?.suspend() }
                    self.endBackgroundDeliveryWindow()
                }
            }
        }
        Task { await worker?.resumeExecution(.backgroundTask) }
    }

    func endBackgroundDeliveryWindow() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    /// Work for `BGAppRefreshTask` / `BGProcessingTask`: an opportunistic heartbeat and pedometer summary, then drain
    /// the queue until it is empty, blocked, or the time budget runs out.
    func performBackgroundWork(budget: Duration) async -> Bool {
        await openStorage()
        await worker?.resumeExecution(.backgroundTask)
        await refreshActivityAfterWake()
        await recordPedometerSummary()
        await syncHealthIfDue()
        await maybeHeartbeat(trigger: "background_refresh")
        guard let worker else { return false }
        let phase = await worker.waitUntilSettled(timeout: budget)
        await refreshStats()
        BackgroundTasks.scheduleAll(hasBacklog: queue.sendableCount > 0)
        if case .idle = phase { return true }
        return false
    }

    func protectedDataBecameAvailable() async {
        await openStorage()
        resolveEndpoint()
        await worker?.configurationChanged()
    }
}
