import PulseExporterCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section("Export") {
                NavigationLink { EndpointSettingsView() } label: {
                    LabeledContent("Pulse endpoint") {
                        Text(model.currentFingerprint == nil ? "Not configured" : (model.credentialConfigured ? "Configured" : "No credential"))
                    }
                }
                .accessibilityIdentifier("settings.endpoint")
                NavigationLink("Device label") { DeviceLabelView() }
            }
            Section("Collection") {
                NavigationLink { CollectionSettingsView() } label: {
                    LabeledContent("Tracking mode") { Text(model.settings.preset.title) }
                }
                .accessibilityIdentifier("settings.collection")
                NavigationLink("Sensors and events") { SensorSettingsView() }
                NavigationLink { GeocodingSettingsView() } label: {
                    LabeledContent("Reverse geocoding") { Text(model.settings.geocoding.enabled ? "On" : "Off") }
                }
                NavigationLink { ZonesListView() } label: {
                    LabeledContent("Geozones") { Text("\(model.zones.count)") }
                }
            }
            Section("Device") {
                NavigationLink("Permissions and capabilities") { CapabilitiesView() }
                NavigationLink("Storage and data") { StorageSettingsView() }
                NavigationLink("Diagnostics") { DiagnosticsView() }
            }
            Section("About") {
                NavigationLink("Privacy") { PrivacyView() }
                LabeledValue(label: "Version", value: "\(model.producer.appVersion) (\(model.producer.appBuild))")
                LabeledValue(label: "Event schema", value: "v\(telemetrySchemaVersion)")
            }
        }
        .navigationTitle("Settings")
    }
}

// MARK: - Endpoint

struct EndpointSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var url = ""
    @State private var headerName = "Authorization"
    @State private var allowLocalHTTP = false
    @State private var credential = ""
    @State private var replaceCredential = false
    @State private var issues: [ValidationIssue] = []
    @State private var saved = false
    @State private var confirmPublish = false
    @State private var confirmRemoveCredential = false

    var body: some View {
        Form {
            Section {
                TextField("https://pulse.example.com/api/v1/publish/evt.ios.device.telemetry.my-phone", text: $url, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .accessibilityIdentifier("endpoint.url")
            } header: {
                Text("Publish URL")
            } footer: {
                Text("The full Pulse publish URL including the subject. Every event is POSTed to this URL, one per request. HTTPS is required.")
            }
            Section {
                TextField("Header name", text: $headerName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if model.credentialConfigured && !replaceCredential {
                    LabeledContent("Value") { Text("Saved in Keychain").foregroundStyle(.secondary) }
                    Button("Replace value") { replaceCredential = true }
                    Button("Remove value", role: .destructive) { confirmRemoveCredential = true }
                } else {
                    SecureField("Bearer pulse_…", text: $credential)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("endpoint.credential")
                }
            } header: {
                Text("Authentication")
            } footer: {
                Text("For Pulse use “Authorization” with “Bearer pulse_…”. The value is stored only in the Keychain on this device (not in backups) and is never shown again, logged or included in diagnostics.")
            }
            Section {
                Toggle("Allow http for local development", isOn: $allowLocalHTTP)
            } footer: {
                Text("Only for localhost, private network addresses (10.x, 172.16–31.x, 192.168.x, fd00::/8) and .local names. Traffic, including the credential, is not encrypted.")
            }
            if !issues.isEmpty {
                Section("Check") {
                    ForEach(issues) { issue in
                        Label(issue.message, systemImage: issue.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(issue.severity == .error ? .red : .orange)
                            .font(.footnote)
                    }
                }
            }
            Section {
                Button("Save") { Task { await save() } }
                    .accessibilityIdentifier("endpoint.save")
                if saved && !issues.contains(where: { $0.severity == .error }) {
                    Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            connectionTestSection
        }
        .navigationTitle("Pulse endpoint")
        .onAppear(perform: load)
        .confirmationDialog("Publish a real test event?", isPresented: $confirmPublish, titleVisibility: .visible) {
            Button("Publish test event") { Task { await model.runConnectionTest(publish: true) } }
        } message: {
            Text("This sends one diagnostics.connection_test event to the configured subject. Repeated authentication failures can get this device's IP address banned by Pulse for a while.")
        }
        .confirmationDialog("Remove the saved credential?", isPresented: $confirmRemoveCredential, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                Task {
                    issues = await model.saveEndpoint(url: url, headerName: headerName, allowInsecureLocalHTTP: allowLocalHTTP, credential: "")
                }
            }
        }
    }

    private var connectionTestSection: some View {
        Section {
            Button("Check server (no event sent)") { Task { await model.runConnectionTest(publish: false) } }
                .disabled(model.connectionTestRunning)
            Button("Publish test event…") { confirmPublish = true }
                .disabled(model.connectionTestRunning || !model.credentialConfigured || model.connectionTestBlockedUntil != nil)
            if model.connectionTestRunning { ProgressView() }
            if let result = model.lastConnectionTest {
                ForEach(result.steps) { step in
                    VStack(alignment: .leading, spacing: 2) {
                        Label(step.title, systemImage: step.ok == true ? "checkmark.circle.fill" : (step.ok == false ? "xmark.circle.fill" : "circle"))
                            .foregroundStyle(step.ok == true ? .green : (step.ok == false ? .red : .secondary))
                        Text(step.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Connection test")
        } footer: {
            Text("Save first. The server check calls the unauthenticated /api/v1/health on the same host.")
        }
    }

    private func load() {
        url = model.settings.endpoint.url
        headerName = model.settings.endpoint.headerName
        allowLocalHTTP = model.settings.endpoint.allowInsecureLocalHTTP
        issues = ConfigurationValidator.validate(model.settings.endpoint).issues.filter { !url.isEmpty || $0.field != .url }
    }

    private func save() async {
        let newCredential: String? = (replaceCredential || !model.credentialConfigured) && !credential.isEmpty ? credential : nil
        issues = await model.saveEndpoint(url: url, headerName: headerName, allowInsecureLocalHTTP: allowLocalHTTP, credential: newCredential)
        saved = !issues.contains { $0.severity == .error }
        if saved {
            credential = ""
            replaceCredential = false
        }
    }
}

struct DeviceLabelView: View {
    @Environment(AppModel.self) private var model
    @State private var label = ""
    @State private var problems: [ValidationIssue] = []

    var body: some View {
        Form {
            Section {
                TextField("e.g. Work iPad", text: $label)
                ForEach(problems) { Text($0.message).foregroundStyle(.red).font(.footnote) }
            } footer: {
                Text("Optional. Sent as device_label with every event so you can tell devices apart. Do not use personal information you would not want stored on the server.")
            }
            Button("Save") {
                problems = ConfigurationValidator.validateDeviceLabel(label)
                guard problems.isEmpty else { return }
                let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
                model.update { $0.deviceLabel = trimmed.isEmpty ? nil : trimmed }
            }
        }
        .navigationTitle("Device label")
        .onAppear { label = model.settings.deviceLabel ?? "" }
    }
}

// MARK: - Collection

struct CollectionSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                Picker("Mode", selection: binding(\.preset)) {
                    ForEach(CollectionPreset.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } footer: {
                Text(model.settings.preset.summary)
            }
            Section {
                Toggle("Collect in the background", isOn: Binding(
                    get: { model.settings.backgroundCollection },
                    set: { newValue in
                        model.update { $0.backgroundCollection = newValue }
                        if newValue { model.requestLocationPermission(always: true) }
                    }))
                Toggle("Show location indicator in background", isOn: binding(\.showsBackgroundLocationIndicator))
            } footer: {
                Text("Background collection needs “Always” location access. iOS may still pause or delay updates (Low Power Mode, poor signal, the app being force-quit). Significant-change and visit monitoring can relaunch the app after it was terminated by the system, but not after you force-quit it. With the indicator off, iOS shows no blue pill while the app tracks in the background; Settings → Privacy → Location Services still lists the app's access.")
            }
            if model.settings.preset == .custom {
                Section("Custom") {
                    Picker("Accuracy", selection: binding(\.custom.accuracy)) {
                        ForEach(LocationAccuracyLevel.allCases, id: \.self) { Text($0.rawValue.replacingOccurrences(of: "_", with: " ")).tag($0) }
                    }
                    Stepper("Distance filter: \(Int(model.settings.custom.distanceFilterM ?? 0)) m", value: Binding(
                        get: { model.settings.custom.distanceFilterM ?? 0 },
                        set: { v in model.update { $0.custom.distanceFilterM = v <= 0 ? nil : v } }), in: 0...1000, step: 5)
                    Toggle("Pause automatically", isOn: binding(\.custom.pausesAutomatically))
                }
            }
            if model.settings.preset == .adaptive {
                AdaptiveRulesSection()
            }
            Section {
                Stepper("Minimum movement: \(Int(model.settings.locationFilter.minDistanceM)) m", value: binding(\.locationFilter.minDistanceM), in: 0...500, step: 5)
                Stepper("Minimum interval: \(Int(model.settings.locationFilter.minIntervalS)) s", value: binding(\.locationFilter.minIntervalS), in: 0...600, step: 1)
                Stepper("Record when still every: \(Int(model.settings.locationFilter.maxSilenceS / 60)) min", value: binding(\.locationFilter.maxSilenceS), in: 60...3600, step: 60)
            } header: {
                Text("Sample filter")
            } footer: {
                Text("Readings closer and sooner than these thresholds are dropped. Invalid fixes and fixes older than the last recorded one are always dropped.")
            }
        }
        .navigationTitle("Tracking mode")
    }

    private func binding<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { model.settings[keyPath: keyPath] }, set: { v in model.update { $0[keyPath: keyPath] = v } })
    }
}

struct AdaptiveRulesSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            Toggle("Thermal protection", isOn: binding(\.thermalRule))
            Toggle("Low battery (≤ \(Int(model.settings.adaptive.lowBatteryPercent)) %)", isOn: binding(\.lowBatteryRule))
            Toggle("Respect Low Power Mode", isOn: binding(\.lowPowerModeRule))
            Toggle("Charging + driving → high accuracy", isOn: binding(\.chargingDrivingRule))
            Toggle("Driving → driving profile", isOn: binding(\.drivingRule))
            Toggle("Walking, running, cycling", isOn: binding(\.activeMotionRule))
            Toggle("Stationary → low power", isOn: binding(\.stationaryRule))
            Toggle("Detect driving from speed (no motion data)", isOn: binding(\.speedFallback))
        } header: {
            Text("Adaptive rules")
        } footer: {
            Text("Higher rules win. Thermal and battery protections apply immediately; other changes wait for the condition to hold (30 s to upgrade, 2–3 min to downgrade) and happen at most once a minute. Adaptive mode can only react while iOS lets the app run, so in the low-power profile a drive may be noticed only at the next significant-change or visit wake. Enable Motion in Sensors for best results.")
        }
    }

    private func binding(_ keyPath: WritableKeyPath<AdaptiveRuleSettings, Bool>) -> Binding<Bool> {
        Binding(get: { model.settings.adaptive[keyPath: keyPath] }, set: { v in model.update { $0.adaptive[keyPath: keyPath] = v } })
    }
}

struct SensorSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                Toggle("Motion activity", isOn: Binding(
                    get: { model.settings.motionEnabled },
                    set: { v in
                        model.update { $0.motionEnabled = v }
                        if v { model.requestMotionPermission() }
                    }))
                    .disabled(!MotionProvider.activityAvailable)
                Toggle("Step count summaries", isOn: Binding(
                    get: { model.settings.pedometerEnabled },
                    set: { v in
                        model.update { $0.pedometerEnabled = v }
                        if v { model.requestMotionPermission() }
                    }))
                    .disabled(!MotionProvider.pedometerAvailable)
            } header: {
                Text("Motion")
            } footer: {
                Text(MotionProvider.activityAvailable
                    ? "Activity classification (stationary, walking, running, cycling, automotive) with confidence, and periodic step summaries. No raw sensor streams."
                    : "This device has no motion coprocessor; adaptive mode will infer driving from location speed instead.")
            }
            Section {
                Toggle("Barometer", isOn: Binding(
                    get: { model.settings.barometerEnabled },
                    set: { v in
                        model.update { $0.barometerEnabled = v }
                        if v { model.requestMotionPermission() }
                    }))
                    .disabled(!BarometerProvider.relativeAvailable)
                    .accessibilityIdentifier("toggle.barometer")
            } header: {
                Text("Air pressure")
            } footer: {
                Text(BarometerProvider.relativeAvailable
                    ? "Adds the latest air pressure, the change in height since logging started (about ±1 m, good for stairs and floors) and, where supported, barometric altitude to each location sample. Uses the Motion & Fitness permission. No separate events are recorded."
                    : "This device has no barometer.")
            }
            Section {
                Toggle("Daily Health summary", isOn: Binding(
                    get: { model.settings.healthDailySummaryEnabled },
                    set: { v in Task { await model.setHealthDailySummary(enabled: v) } }))
                    .disabled(!HealthProvider.isAvailable)
                    .accessibilityIdentifier("toggle.health")
                if model.settings.healthDailySummaryEnabled {
                    NavigationLink {
                        HealthMetricsView()
                    } label: {
                        LabeledContent("Data to include", value: "\(model.settings.selectedHealthTypes.count) selected")
                    }
                    .accessibilityIdentifier("health.metrics")
                    LabeledValue(label: "Last day sent", value: model.healthLastSyncedDay ?? "None yet")
                    if let status = model.healthStatus {
                        Text(status).font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("Send the last 7 days again") {
                        Task { await model.syncHealthIfDue(resend: true) }
                    }
                }
            } header: {
                Text("Health")
            } footer: {
                Text(HealthProvider.isAvailable
                    ? "Once a day (after 02:00, when Apple Watch data has synced) sends the previous day's values for the data you choose. Health merges iPhone and Apple Watch like the Health app does. Missed days are filled in, up to 7 back. Sending days again marks them \"resent\"; keep the newest summary per date. Read-only; Health access can be changed in the Health app."
                    : "Health data is not available on this device.")
            }
            Section("Device") {
                Toggle("Battery level and charging", isOn: binding(\.batteryEnabled))
                Toggle("Network path changes", isOn: binding(\.networkEnabled))
                Toggle("App lifecycle", isOn: binding(\.lifecycleEnabled))
                Toggle("Heartbeat", isOn: binding(\.heartbeatEnabled))
                if model.settings.heartbeatEnabled {
                    Stepper("Every \(Int(model.settings.heartbeatIntervalS / 60)) min", value: binding(\.heartbeatIntervalS), in: 300...7200, step: 300)
                }
            }
            Section {
                Toggle("Current Wi-Fi network", isOn: binding(\.wifiEnabled))
                    .disabled(!WiFiInfoProvider.isEntitled)
            } header: {
                Text("Wi-Fi")
            } footer: {
                Text(WiFiInfoProvider.isEntitled
                    ? "Records the SSID/BSSID of the network this device is joined to. iOS does not allow scanning for other networks."
                    : "Unavailable in this build: requires the Access Wi-Fi Information entitlement from a paid developer team. See README.")
            }
            Section {
                Text("Heartbeats are only recorded when the app is already running (foreground, background refresh, or a location wake). Periods when iOS kept the app suspended are never filled in.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Sensors and events")
    }

    private func binding<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { model.settings[keyPath: keyPath] }, set: { v in model.update { $0[keyPath: keyPath] = v } })
    }
}

// MARK: - Geocoding

struct GeocodingSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var showPrivacy = false

    var body: some View {
        Form {
            Section {
                Toggle("Reverse geocoding", isOn: Binding(
                    get: { model.settings.geocoding.enabled },
                    set: { v in
                        if v && !model.settings.geocoding.privacyAcknowledged {
                            showPrivacy = true
                        } else {
                            model.update { $0.geocoding.enabled = v }
                        }
                    }))
                .accessibilityIdentifier("toggle.geocoding")
            } footer: {
                Text("Looks up a human-readable address, and optionally nearby place names, for some recorded locations using Apple Maps. Coordinates are sent to Apple for the lookup. Results are sent to Pulse as separate location.geocoded events; location events are never delayed or changed.")
            }
            if model.settings.geocoding.enabled {
                Section("When to look up") {
                    Stepper("At most every \(Int(model.settings.geocoding.minIntervalS / 60)) min", value: binding(\.minIntervalS), in: 60...3600, step: 60)
                    Stepper("After moving \(Int(model.settings.geocoding.minDistanceM)) m", value: binding(\.minDistanceM), in: 50...5000, step: 50)
                    Stepper("Only fixes better than \(Int(model.settings.geocoding.maxHorizontalAccuracyM)) m", value: binding(\.maxHorizontalAccuracyM), in: 10...500, step: 10)
                }
                Section {
                    Toggle("Nearby places", isOn: binding(\.nearbyPlacesEnabled))
                        .accessibilityIdentifier("toggle.nearbyPlaces")
                    if model.settings.geocoding.nearbyPlacesEnabled {
                        Stepper("Up to \(model.settings.geocoding.nearbyLimit) closest", value: binding(\.nearbyLimit), in: 1...25)
                        Stepper("Within \(Int(model.settings.geocoding.nearbyRadiusM)) m", value: binding(\.nearbyRadiusM), in: 50...500, step: 25)
                    }
                } header: {
                    Text("Places")
                } footer: {
                    Text("Adds named places around the fix (shops, cafés, stops…), closest first with their distance, to each location.geocoded event. They are candidates, not proof of where you are, so they are only looked up for fixes better than \(Int(model.settings.geocoding.nearbyMaxAccuracyM)) m. Uses the same Apple Maps lookups and cache as addresses.")
                }
                Section {
                    Stepper("Keep results \(Int(model.settings.geocoding.cacheTTLHours)) h", value: binding(\.cacheTTLHours), in: 1...168, step: 1)
                    Stepper("Reuse within \(Int(model.settings.geocoding.cacheReuseRadiusM)) m", value: binding(\.cacheReuseRadiusM), in: 5...100, step: 5)
                } header: {
                    Text("Cache")
                } footer: {
                    Text("Cached results are reused only very close to where they were looked up, and are always labelled with their age, source coordinate and distance.")
                }
                Section("Status") {
                    LabeledValue(label: "State", value: stateText)
                    LabeledValue(label: "Lookups", value: "\(model.geocodingStatus.lookups)")
                    LabeledValue(label: "Cache hits", value: "\(model.geocodingStatus.cacheHits)")
                    LabeledValue(label: "No result", value: "\(model.geocodingStatus.noResults)")
                    LabeledValue(label: "Failures", value: "\(model.geocodingStatus.failures)")
                    if let error = model.geocodingStatus.lastError {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Reverse geocoding")
        .alert("Send coordinates to Apple?", isPresented: $showPrivacy) {
            Button("Enable") {
                model.update {
                    $0.geocoding.privacyAcknowledged = true
                    $0.geocoding.enabled = true
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Reverse geocoding sends selected coordinates to Apple's mapping service to get an address. Apple's handling is covered by Apple's privacy policy. Addresses are then exported to your Pulse server.")
        }
    }

    private var stateText: String {
        switch model.geocodingStatus.state {
        case .disabled: "Off"
        case .idle: "Idle"
        case .lookingUp: "Looking up"
        case .waitingForNetwork: "Waiting for network"
        case .waitingForUploadBacklog: "Waiting for uploads to catch up"
        case .throttled(let until): "Rate limited until \(until.formatted(date: .omitted, time: .shortened))"
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<GeocodingSettings, T>) -> Binding<T> {
        Binding(get: { model.settings.geocoding[keyPath: keyPath] }, set: { v in model.update { $0.geocoding[keyPath: keyPath] = v } })
    }
}

// MARK: - Capabilities, storage, diagnostics, privacy

struct CapabilitiesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section {
                ForEach(Capability.allCases, id: \.self) { capability in
                    CapabilityRow(capability: capability, state: model.capabilities[capability], openSettings: model.openSystemSettings)
                }
            } footer: {
                Text("“Available, off” means you can turn it on in this app. Denied or restricted permissions can only be changed in the Settings app.")
            }
            Section("Request access") {
                Button("Location while using the app") { model.requestLocationPermission(always: false) }
                Button("Location always (background)") { model.requestLocationPermission(always: true) }
                Button("Motion and fitness") { model.requestMotionPermission() }
                Button("Open Settings") { model.openSystemSettings() }
            }
        }
        .navigationTitle("Capabilities")
        .onAppear { model.refreshCapabilities() }
    }
}

struct StorageSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmDeleteAll = false
    @State private var confirmResetID = false

    var body: some View {
        Form {
            Section("Queue") {
                LabeledValue(label: "Queued events", value: "\(model.queue.pendingCount)")
                LabeledValue(label: "Failed events", value: "\(model.queue.failedCount)")
                LabeledValue(label: "Size", value: Format.bytes(model.queue.totalBytes))
                NavigationLink("Manage queue") { QueueManagementView() }
            }
            Section {
                Stepper("Max events: \(model.settings.storage.maxEvents.formatted())", value: Binding(
                    get: { model.settings.storage.maxEvents },
                    set: { v in model.update { $0.storage.maxEvents = v } }), in: 1_000...1_000_000, step: 10_000)
                Stepper("Max size: \(Format.bytes(model.settings.storage.maxBytes))", value: Binding(
                    get: { model.settings.storage.maxBytes },
                    set: { v in model.update { $0.storage.maxBytes = v } }), in: 10_000_000...2_000_000_000, step: 50_000_000)
            } header: {
                Text("Limits")
            } footer: {
                Text("When a limit is reached, new events are not saved (and counted as “not saved”). Queued events are never deleted automatically.")
            }
            Section {
                Button("Reset installation ID") { confirmResetID = true }
                Button("Delete all local data", role: .destructive) { confirmDeleteAll = true }
                    .accessibilityIdentifier("storage.deleteAll")
            } footer: {
                Text("Installation ID: \(String(model.installationId.prefix(8)))…. Deleting removes queued and failed events, delivery history, counters, the address cache, zones and the map trail. Data already sent to Pulse is not affected.")
            }
        }
        .navigationTitle("Storage and data")
        .task { await model.refreshStats() }
        .confirmationDialog("Delete all local data?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Delete everything", role: .destructive) { Task { await model.deleteAllLocalData() } }
        } message: {
            Text("Unsent events will be lost. This cannot be undone.")
        }
        .confirmationDialog("Reset installation ID?", isPresented: $confirmResetID, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { Task { await model.resetInstallationId() } }
        } message: {
            Text("New events will carry a new random installation ID. Events already queued keep the old one.")
        }
    }
}

struct DiagnosticsView: View {
    @Environment(AppModel.self) private var model
    @State private var exportURL: URL?

    var body: some View {
        List {
            Section("Delivery") {
                LabeledValue(label: "Phase", value: model.delivery.phase.label)
                LabeledValue(label: "Consecutive failures", value: "\(model.delivery.consecutiveFailures)")
                LabeledValue(label: "Last attempt", value: Format.age(model.delivery.lastAttemptAt))
            }
            Section("Recorder") {
                LabeledValue(label: "Recorded this session", value: "\(model.recorderStatus.sessionRecorded)")
                LabeledValue(label: "Buffered (storage locked)", value: "\(model.recorderStatus.buffered)")
                LabeledValue(label: "Lost while locked", value: "\(model.recorderStatus.lostWhileUnavailable)")
                if let error = model.recorderStatus.lastError { Text(error.userMessage).font(.footnote) }
            }
            if !model.storeNotes.isEmpty {
                Section("Storage notes") { ForEach(model.storeNotes, id: \.self) { Text($0).font(.footnote) } }
            }
            Section {
                if let exportURL {
                    ShareLink("Share diagnostics report", item: exportURL)
                } else {
                    Button("Prepare diagnostics report") { Task { exportURL = await model.exportDiagnostics() } }
                }
            } footer: {
                Text("The report contains settings, statuses, counters and recent delivery results. It never contains the credential, coordinates, addresses or event payloads; URLs are reduced to origin and path.")
            }
        }
        .navigationTitle("Diagnostics")
    }
}

struct PrivacyView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("What is collected").font(.headline)
                Text("Only what you enable: location samples and visits, motion activity and step summaries, battery and power state, network path, app lifecycle, geozone transitions, and optionally the current Wi-Fi network and reverse-geocoded addresses.")
                Text("Where it goes").font(.headline)
                Text("Events are stored on this device until they are delivered to the single Pulse endpoint you configure. There is no analytics, advertising or third-party SDK. Reverse geocoding, when enabled, sends coordinates to Apple Maps.")
                Text("On this device").font(.headline)
                Text("The queue is stored in the app's container with file protection and excluded from backups. The credential is stored in the Keychain and never leaves this device except in the configured header. You can delete all local data in Settings → Storage and data.")
                Text("Identifiers").font(.headline)
                Text("A random installation ID identifies this app install in your data. It is reset when you reinstall the app or reset it in settings. No advertising identifier is used.")
            }
            .padding()
        }
        .navigationTitle("Privacy")
    }
}
