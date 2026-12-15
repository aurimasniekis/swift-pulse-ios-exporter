import PulseExporterCore
import SwiftUI

@main
struct PulseExporterApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(delegate.model)
        }
        .onChange(of: scenePhase) { _, phase in
            Task { await delegate.model.scenePhaseChanged(phase) }
        }
    }
}
