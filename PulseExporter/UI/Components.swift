import PulseExporterCore
import SwiftUI

enum Format {
    static func age(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "never" }
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 5 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: now)
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func coordinate(_ lat: Double, _ lon: Double) -> String {
        String(format: "%.5f, %.5f", lat, lon)
    }

    static func metres(_ value: Double) -> String {
        Measurement(value: value.rounded(), unit: UnitLength.meters)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .standard)
    }
}

/// A coloured status capsule. Colour is never the only signal: the label carries the meaning.
struct StatusBadge: View {
    enum Tone { case good, neutral, warning, bad }
    var text: String
    var tone: Tone

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
            .accessibilityLabel("Status: \(text)")
    }

    private var color: Color {
        switch tone {
        case .good: .green
        case .neutral: .secondary
        case .warning: .orange
        case .bad: .red
        }
    }
}

extension DeliveryPhase {
    var tone: StatusBadge.Tone {
        switch self {
        case .idle: .good
        case .sending, .stopped, .suspended: .neutral
        case .waitingToRetry, .waitingForNetwork, .pausedByUser, .notConfigured: .warning
        case .blocked, .storageUnavailable: .bad
        }
    }

    var detail: String? {
        switch self {
        case .sending(_, let type): "Sending \(type)"
        case .waitingToRetry(let until, let reason): "\(reason). Next attempt \(Format.age(until))."
        case .blocked(let reason): reason.message
        case .notConfigured(let why): why
        case .storageUnavailable(let why): why
        default: nil
        }
    }
}

extension CapabilityState {
    var tone: StatusBadge.Tone {
        switch self {
        case .enabled: .good
        case .availableDisabled, .notDetermined: .neutral
        case .temporarilyUnavailable: .warning
        case .denied, .restricted, .unsupported: .bad
        }
    }
}

struct CapabilityRow: View {
    var capability: Capability
    var state: CapabilityState
    var openSettings: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(capability.title)
                Spacer()
                StatusBadge(text: state.label, tone: state.tone)
            }
            if let detail = state.detail {
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
            if (state == .denied || state == .restricted), let openSettings {
                Button("Open Settings", action: openSettings).font(.footnote)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct LabeledValue: View {
    var label: String
    var value: String
    var body: some View {
        LabeledContent(label) {
            Text(value).multilineTextAlignment(.trailing).foregroundStyle(.secondary)
        }
    }
}

extension ZoneState {
    var title: String {
        switch self {
        case .unknown: "Unknown"
        case .inside: "Inside"
        case .outside: "Outside"
        }
    }
}
