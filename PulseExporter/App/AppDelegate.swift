import PulseExporterCore
import UIKit

/// Registers background tasks and starts the model as early as possible, including relaunches by Core Location
/// (significant change, visits, geozones) where no UI is shown.
final class AppDelegate: NSObject, UIApplicationDelegate {
    let model = AppModel()

    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        BackgroundTasks.register { [weak self] in self?.model }
        let launchedInBackground = application.applicationState == .background
        // The `.location` launch option is deprecated in iOS 26; a background launch is reported as such and the
        // location delegate callbacks deliver whatever woke the app.
        let reason: String? = launchedInBackground ? "background_launch" : nil
        NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let model = self?.model else { return }
                Task { await model.protectedDataBecameAvailable() }
            }
        }
        Task { await model.start(launchedInBackground: launchedInBackground, launchReason: reason) }
        return true
    }
}
