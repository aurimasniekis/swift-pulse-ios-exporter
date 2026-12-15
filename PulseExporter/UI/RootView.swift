import PulseExporterCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.settings.onboardingCompleted {
            MainTabView()
        } else {
            OnboardingView()
        }
    }
}

struct MainTabView: View {
    enum Tab: Hashable { case dashboard, map, events, settings }
    @State private var selection: Tab = .dashboard

    var body: some View {
        TabView(selection: $selection) {
            SwiftUI.Tab("Dashboard", systemImage: "gauge.with.dots.needle.33percent", value: .dashboard) {
                NavigationStack { DashboardView() }
            }
            SwiftUI.Tab("Map", systemImage: "map", value: .map) {
                NavigationStack { MapScreen() }
            }
            SwiftUI.Tab("Events", systemImage: "list.bullet.rectangle", value: .events) {
                NavigationStack { EventsView() }
            }
            SwiftUI.Tab("Settings", systemImage: "gearshape", value: .settings) {
                NavigationStack { SettingsView() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
}
