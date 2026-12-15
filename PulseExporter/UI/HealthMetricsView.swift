import PulseExporterCore
import SwiftUI

/// Chooses which Health data the daily summary includes, from every type HealthKit offers on this iOS version.
/// Leaving the screen asks Health for access to newly selected types (HealthKit only shows types it has not asked
/// about).
struct HealthMetricsView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var selectedOnly = false

    private var selected: Set<HealthDataType> { model.settings.selectedHealthTypes }

    private func visible(_ section: HealthSection) -> [HealthDataType] {
        HealthCatalog.types(in: section).filter { type in
            HealthProvider.isSupported(type)
                && (!selectedOnly || selected.contains(type))
                && (query.isEmpty || type.title.localizedCaseInsensitiveContains(query)
                    || type.keys.contains { $0.localizedCaseInsensitiveContains(query) })
        }
    }

    var body: some View {
        List {
            Section {
                Toggle("Show selected only", isOn: $selectedOnly)
            } footer: {
                Text("\(selected.count) selected. Only data you have in Health is sent; types without samples on a day are left out.")
            }
            ForEach(HealthSection.allCases, id: \.self) { section in
                let types = visible(section)
                if !types.isEmpty {
                    Section {
                        ForEach(types) { type in
                            Toggle(isOn: Binding(
                                get: { selected.contains(type) },
                                set: { model.setHealthTypes([type], selected: $0) })
                            ) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(type.title)
                                    Text(type.keys.joined(separator: ", "))
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("health.type.\(type.identifier)")
                        }
                    } header: {
                        HStack {
                            Text(section.title)
                            Spacer()
                            let allOn = types.allSatisfy { selected.contains($0) }
                            Button(allOn ? "None" : "All") { model.setHealthTypes(types, selected: !allOn) }
                                .font(.caption)
                                .textCase(nil)
                        }
                    } footer: {
                        if section == .sleep {
                            Text("Sleep readings cover 18:00 the evening before until 18:00 on the day, so a night counts toward the morning it ends in. Overlapping records from Apple Watch, iPhone and other apps are merged, never counted twice.")
                        }
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Search Health data")
        .navigationTitle("Health data")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            Task { await model.requestHealthAuthorization() }
        }
    }
}
