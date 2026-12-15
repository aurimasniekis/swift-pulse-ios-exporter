import PulseExporterCore
import SwiftUI

/// Explains the app before anything is collected. Permissions are requested progressively, only when the feature that
/// needs them is turned on, never all at once at launch.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var page = 0

    var body: some View {
        NavigationStack {
            TabView(selection: $page) {
                welcome.tag(0)
                privacy.tag(1)
                permissions.tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))
            .safeAreaInset(edge: .bottom) {
                Button {
                    if page < 2 { withAnimation { page += 1 } } else { finish() }
                } label: {
                    Text(page < 2 ? "Continue" : "Get started").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding()
                .accessibilityIdentifier("onboarding.continue")
            }
        }
    }

    private var welcome: some View {
        OnboardingPage(
            systemImage: "waveform.path.ecg", title: "Pulse Exporter",
            text: "Records telemetry from this device — location, visits, motion, battery, network and more — and sends it to your own Pulse server, one event at a time. Events are queued on the device while offline and delivered in order later.")
    }

    private var privacy: some View {
        OnboardingPage(
            systemImage: "lock.shield", title: "Your data, your server",
            text: "Nothing is collected until you turn it on, and nothing is sent anywhere except the Pulse endpoint you configure. There are no analytics or third-party services. Reverse geocoding (addresses) is optional and uses Apple Maps.")
    }

    private var permissions: some View {
        OnboardingPage(
            systemImage: "location.circle", title: "Permissions when needed",
            text: "Location access is requested when you start collecting. “Always” access is only requested if you enable background collection or geozones. Motion access is requested only if you enable motion data. You can review everything in Settings → Permissions.")
    }

    private func finish() {
        model.update { $0.onboardingCompleted = true }
    }
}

private struct OnboardingPage: View {
    var systemImage: String
    var title: String
    var text: String

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: systemImage)
                    .font(.system(size: 64))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                    .padding(.top, 48)
                Text(title).font(.largeTitle.bold()).multilineTextAlignment(.center)
                Text(text).font(.body).multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
    }
}
