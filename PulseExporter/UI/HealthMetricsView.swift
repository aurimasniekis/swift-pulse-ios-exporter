import PulseExporterCore
import SwiftUI

/// Chooses which Health data the daily summary includes. Leaving the screen asks Health for access to any newly
/// selected types (HealthKit shows its sheet only for types it has not asked about).
struct HealthMetricsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            ForEach(HealthMetricCategory.allCases, id: \.self) { category in
                let metrics = HealthMetric.allCases.filter { $0.category == category }
                Section {
                    ForEach(metrics) { metric in
                        Toggle(isOn: Binding(
                            get: { model.settings.selectedHealthMetrics.contains(metric) },
                            set: { model.setHealthMetric(metric, selected: $0) })
                        ) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(metric.title)
                                Text(metric.keys.joined(separator: ", "))
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("health.metric.\(metric.rawValue)")
                    }
                } header: {
                    HStack {
                        Text(category.title)
                        Spacer()
                        let allOn = metrics.allSatisfy { model.settings.selectedHealthMetrics.contains($0) }
                        Button(allOn ? "None" : "All") { model.setHealthMetrics(metrics, selected: !allOn) }
                            .font(.caption)
                            .textCase(nil)
                    }
                } footer: {
                    if category == .sleep {
                        Text("Sleep covers 18:00 the evening before until 18:00 on the day, so a night counts toward the morning it ends in. Overlapping records from Apple Watch, iPhone and other apps are merged, never counted twice.")
                    }
                }
            }
        }
        .navigationTitle("Health data")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            Task { await model.requestHealthAuthorization() }
        }
    }
}
