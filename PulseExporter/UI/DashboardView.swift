import PulseExporterCore
import SwiftUI

struct DashboardView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            switchesSection
            problemsSection
            deliverySection
            locationSection
            deviceSection
            if !model.capabilities.warnings.isEmpty { capabilitiesSection }
        }
        .navigationTitle("Pulse Exporter")
        .refreshable { await model.refreshStats() }
        .task {
            // Keep relative times and queue numbers fresh while visible.
            while !Task.isCancelled {
                await model.refreshStats()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    // MARK: Sections

    private var switchesSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { model.settings.collectionEnabled },
                set: { newValue in
                    if newValue { model.requestLocationPermission(always: model.settings.backgroundCollection) }
                    model.update { $0.collectionEnabled = newValue }
                }
            )) {
                Label("Collect telemetry", systemImage: "location.circle")
            }
            .accessibilityIdentifier("toggle.collection")
            Toggle(isOn: Binding(
                get: { !model.settings.uploadPaused },
                set: { newValue in model.update { $0.uploadPaused = !newValue } }
            )) {
                Label("Upload to Pulse", systemImage: "arrow.up.circle")
            }
            .accessibilityIdentifier("toggle.upload")
            if model.settings.collectionEnabled, let profile = model.effectiveProfile {
                LabeledContent("Tracking") {
                    VStack(alignment: .trailing) {
                        Text(model.settings.preset == .adaptive ? "Adaptive · \(profile.profile.title)" : profile.profile.title)
                        if model.settings.preset == .adaptive, let reason = model.profileReason {
                            Text(reason).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } footer: {
            Text("Collecting and uploading are independent: collected events stay queued on this device while uploads are paused.")
        }
    }

    @ViewBuilder
    private var problemsSection: some View {
        let problems = actionableProblems
        if !problems.isEmpty {
            Section("Needs attention") {
                ForEach(problems, id: \.self) { problem in
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                }
                if case .blocked = model.delivery.phase {
                    Button("Resume uploads") { Task { _ = await model.resumeDelivery() } }
                }
                if model.queue.unboundCount > 0, model.currentFingerprint != nil {
                    NavigationLink("Review \(model.queue.unboundCount) events for another endpoint") { QueueManagementView() }
                }
            }
        }
    }

    private var deliverySection: some View {
        Section("Delivery") {
            HStack {
                Text("Status")
                Spacer()
                StatusBadge(text: model.delivery.phase.label, tone: model.delivery.phase.tone)
                    .accessibilityIdentifier("delivery.status")
            }
            if let detail = model.delivery.phase.detail {
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
            LabeledValue(label: "Queued", value: "\(model.queue.pendingCount) (\(Format.bytes(model.queue.totalBytes)))")
            if let oldest = model.queue.oldestPendingOccurredAt {
                LabeledValue(label: "Oldest queued", value: Format.age(oldest))
            }
            if model.queue.failedCount > 0 {
                LabeledValue(label: "Failed (kept)", value: "\(model.queue.failedCount)")
            }
            LabeledValue(label: "Last success", value: Format.age(model.delivery.lastSuccessAt))
            if let error = model.delivery.lastError {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Last error · \(Format.age(model.delivery.lastErrorAt))").font(.caption).foregroundStyle(.secondary)
                    Text(error).font(.footnote)
                }
            }
            if model.queue.sendableCount > 0 {
                Button("Retry now") { Task { await model.retryNow() } }
            }
        }
    }

    private var locationSection: some View {
        Section("Location") {
            if let loc = model.lastLocation {
                LabeledValue(label: "Last fix", value: Format.age(model.lastLocationAt))
                LabeledValue(label: "Coordinates", value: Format.coordinate(loc.latitude, loc.longitude))
                LabeledValue(label: "Accuracy", value: "± \(Format.metres(loc.horizontalAccuracyM))")
                if let altitude = loc.altitudeM {
                    LabeledValue(
                        label: "Altitude",
                        value: "\(Format.metres(altitude))" + (loc.verticalAccuracyM.map { " ± \(Format.metres($0))" } ?? ""))
                }
                if let baro = loc.barometer {
                    if let pressure = baro.pressureKpa {
                        LabeledValue(label: "Air pressure", value: String(format: "%.2f kPa", pressure))
                    }
                    if let change = baro.relativeAltitudeM {
                        LabeledValue(label: "Height change", value: String(format: "%+.1f m since logging started", change))
                    }
                }
                if let speed = loc.speedMps {
                    LabeledValue(label: "Speed", value: Measurement(value: speed, unit: UnitSpeed.metersPerSecond).formatted(.measurement(width: .abbreviated, usage: .general)))
                }
                AddressSummary()
            } else {
                Text(model.settings.collectionEnabled ? "Waiting for the first location fix…" : "Collection is off.")
                    .foregroundStyle(.secondary)
            }
            if let activity = model.lastActivity {
                LabeledValue(label: "Activity", value: "\(activity.activities.joined(separator: ", ")) (\(activity.confidence))")
            }
            if let steps = model.stepsToday, model.settings.pedometerEnabled {
                LabeledValue(label: "Steps today (iPhone)", value: steps.formatted())
            }
            if let error = model.locationError {
                Text(error).font(.footnote).foregroundStyle(.orange)
            }
        }
    }

    private var deviceSection: some View {
        Section("Device") {
            if let device = model.deviceSnapshot {
                LabeledValue(label: "Battery", value: device.batteryPercent.map { "\(Int($0)) % · \(device.chargeState.rawValue)" } ?? "Not reported")
                LabeledValue(label: "Low Power Mode", value: device.lowPowerMode ? "On" : "Off")
                LabeledValue(label: "Thermal state", value: device.thermal.rawValue.capitalized)
            }
            if let path = model.networkPath {
                LabeledValue(
                    label: "Network",
                    value: ([path.status.replacingOccurrences(of: "_", with: " ")] + path.interfaces).joined(separator: " · ")
                        + (path.isExpensive ? " · expensive" : "") + (path.isConstrained ? " · constrained" : ""))
            }
        }
    }

    private var capabilitiesSection: some View {
        Section("Capabilities") {
            ForEach(model.capabilities.warnings, id: \.0) { capability, state in
                CapabilityRow(capability: capability, state: state, openSettings: model.openSystemSettings)
            }
        }
    }

    private var actionableProblems: [String] {
        var out: [String] = []
        if let storage = model.storageProblem { out.append(storage.userMessage) }
        if let error = model.recorderStatus.lastError, model.recorderStatus.sessionRefused > 0 {
            out.append("\(model.recorderStatus.sessionRefused) events could not be saved: \(error.userMessage)")
        }
        if model.recorderStatus.lostWhileUnavailable > 0 {
            out.append("\(model.recorderStatus.lostWhileUnavailable) events were lost while storage was locked.")
        }
        if case .notConfigured(let why) = model.delivery.phase, model.settings.collectionEnabled { out.append(why) }
        if model.queue.unboundCount > 0 {
            out.append("\(model.queue.unboundCount) queued events were recorded for a different (or no) endpoint and are not being sent.")
        }
        return out
    }
}

/// Address for the latest fix, with age and distance so a cached result is never mistaken for a fresh one.
struct AddressSummary: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.settings.geocoding.enabled, let resolved = model.resolvedPlace, let line = resolved.place?.displayLine {
            let current = model.lastLocation.map { Coordinate(latitude: $0.latitude, longitude: $0.longitude) }
            let fresh = resolved.freshness(currentCoordinate: current, now: Date())
            VStack(alignment: .leading, spacing: 2) {
                Text(line)
                if let nearby = resolved.place?.nearbyPlaces, !nearby.isEmpty {
                    Text("Near " + nearby.prefix(3).map { "\($0.name) (\(Format.metres($0.distanceM)))" }.joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 6) {
                    if resolved.fromCache { StatusBadge(text: "cached", tone: .neutral) }
                    if fresh.isStale { StatusBadge(text: "stale", tone: .warning) }
                    Text("\(Format.age(resolved.fetchedAt))\(fresh.distanceM.map { " · \(Format.metres($0)) from current fix" } ?? "")")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}
