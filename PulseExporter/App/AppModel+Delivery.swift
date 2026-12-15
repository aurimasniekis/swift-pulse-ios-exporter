import Foundation
import PulseExporterCore

/// Endpoint configuration, connection testing and queue actions.
extension AppModel {
    /// Rebuilds the active endpoint from settings + Keychain. Never logs or stores the secret elsewhere.
    func resolveEndpoint() {
        let (destination, _) = ConfigurationValidator.validate(settings.endpoint)
        guard let destination else {
            currentFingerprint = nil
            credentialConfigured = (try? secretStore.read())?.isEmpty == false
            endpointBox.resolution = .notConfigured(
                settings.endpoint.url.isEmpty ? "No Pulse endpoint configured yet." : "The endpoint URL has errors. Check Settings → Pulse endpoint.")
            return
        }
        currentFingerprint = destination.fingerprint
        do {
            guard let value = try secretStore.read(), !value.isEmpty else {
                credentialConfigured = false
                endpointBox.resolution = .notConfigured("No authentication value saved.")
                return
            }
            credentialConfigured = true
            endpointBox.resolution = .ready(
                ActiveEndpoint(destination: destination, credential: Credential(headerName: destination.headerName, value: value)))
        } catch .interactionNotAllowed {
            endpointBox.resolution = .notConfigured("The saved credential is locked until the device is unlocked.")
        } catch {
            endpointBox.resolution = .notConfigured("The saved credential could not be read from the Keychain.")
        }
    }

    /// Validates and saves endpoint settings. `credential == nil` keeps the stored value; an empty string removes it.
    /// Returns the issues; nothing is saved when any is an error.
    @discardableResult
    func saveEndpoint(url: String, headerName: String, allowInsecureLocalHTTP: Bool, credential: String?) async -> [ValidationIssue] {
        let endpoint = EndpointSettings(
            url: url.trimmingCharacters(in: .whitespacesAndNewlines),
            headerName: headerName.trimmingCharacters(in: .whitespacesAndNewlines),
            allowInsecureLocalHTTP: allowInsecureLocalHTTP)
        var (destination, issues) = ConfigurationValidator.validate(endpoint)
        if let credential, !credential.isEmpty {
            issues += ConfigurationValidator.validateHeaderValue(credential, headerName: endpoint.headerName)
        }
        guard destination != nil, !issues.contains(where: { $0.severity == .error }) else { return issues }

        let credentialsChanged = credential != nil || endpoint.headerName != settings.endpoint.headerName
        if let credential {
            do {
                if credential.isEmpty { try secretStore.delete() } else { try secretStore.write(credential) }
            } catch {
                return issues + [ValidationIssue(severity: .error, field: .headerValue, message: "Could not save to the Keychain (\(error)).")]
            }
        }
        update { $0.endpoint = endpoint }
        resolveEndpoint()
        destination = nil
        await recorder.setDestination(currentFingerprint)
        await worker?.configurationChanged()
        if credentialsChanged, case .blocked = delivery.phase {
            _ = await worker?.resumeAfterBlock(credentialsChanged: true)
        }
        await refreshStats()
        return issues
    }

    // MARK: Queue actions

    func retryNow() async { await worker?.wake(.retryNow) }

    /// Manual resume after a block. With unchanged credentials after a 401 this is refused for a short cooldown,
    /// because every 401 counts towards Pulse's automatic IP ban.
    func resumeDelivery() async -> Bool {
        await worker?.resumeAfterBlock(credentialsChanged: false) ?? false
    }

    func retryFailedEvents() async {
        _ = try? await store?.retryFailed()
        await worker?.wake(.userResume)
        await refreshStats()
    }

    func retryFailedEvent(id: UUID) async {
        _ = try? await store?.retryFailed(ids: [id])
        await worker?.wake(.userResume)
        await refreshStats()
    }

    func deleteFailedEvent(id: UUID) async {
        _ = try? await store?.deleteFailed(ids: [id])
        await refreshStats()
    }

    func deleteFailedEvents() async {
        _ = try? await store?.deleteFailed()
        await refreshStats()
    }

    /// Explicit user decision: send events recorded for another (or no) endpoint to the current one.
    func sendUnboundToCurrentEndpoint() async {
        guard let currentFingerprint else { return }
        _ = try? await store?.rebindUnbound(to: currentFingerprint)
        await worker?.configurationChanged()
        await refreshStats()
    }

    func deleteUnboundEvents() async {
        _ = try? await store?.deleteUnbound(currentDestination: currentFingerprint)
        await refreshStats()
    }

    // MARK: Connection test

    static let connectionTestAuthCooldown: TimeInterval = 120

    var connectionTestBlockedUntil: Date? {
        guard let at = lastConnectionTestAuthFailure else { return nil }
        let until = at.addingTimeInterval(Self.connectionTestAuthCooldown)
        return until > Date() ? until : nil
    }

    /// 1. validate configuration, 2. unauthenticated `GET /api/v1/health` when the URL looks like Pulse,
    /// 3. optionally publish one real `diagnostics.connection_test` event (sent directly, not queued, sequence 0).
    func runConnectionTest(publish: Bool) async {
        connectionTestRunning = true
        defer { connectionTestRunning = false }
        var steps: [ConnectionTestResult.Step] = []
        let (destination, issues) = ConfigurationValidator.validate(settings.endpoint)
        let errors = issues.filter { $0.severity == .error }
        guard let destination, errors.isEmpty else {
            steps.append(.init(title: "Configuration", ok: false, detail: errors.map(\.message).joined(separator: " ")))
            lastConnectionTest = ConnectionTestResult(at: Date(), steps: steps)
            return
        }
        steps.append(.init(title: "Configuration", ok: true, detail: Redactor.sanitizedURL(destination.url)))

        if destination.url.path.hasPrefix("/api/v1/publish/"), var health = URLComponents(url: destination.url, resolvingAgainstBaseURL: false) {
            health.path = "/api/v1/health"
            health.query = nil
            if let url = health.url {
                switch await transport.get(url) {
                case .success(let response):
                    steps.append(.init(
                        title: "Server health", ok: (200..<300).contains(response.status),
                        detail: "HTTP \(response.status) in \(response.latencyMs) ms"))
                case .failure(let failure):
                    steps.append(.init(title: "Server health", ok: false, detail: Redactor.redact(failure.message)))
                }
            }
        }

        if publish {
            if let until = connectionTestBlockedUntil {
                steps.append(.init(
                    title: "Publish test event", ok: false,
                    detail: "Paused until \(until.formatted(date: .omitted, time: .standard)) after an authentication failure (Pulse bans an IP after 5 failures in 10 minutes)."))
            } else if case .ready(let active) = endpointBox.resolution {
                let event = TelemetryEvent(
                    id: UUID(), installationId: installationId, deviceLabel: settings.deviceLabel, type: .connectionTest,
                    occurredAt: Date(), recordedAt: Date(), sequence: 0, producer: producer, context: captureContext(),
                    payload: .connectionTest(ConnectionTestPayload()))
                do {
                    let request = try PulseEventAdapter.prepare(event, destination: active.destination)
                    let result = await transport.send(request, credential: active.credential)
                    let latency = (try? result.get().latencyMs).map { " in \($0) ms" } ?? ""
                    switch ResponseClassifier.classify(result) {
                    case .delivered(let ack):
                        let detail = ack.map { "Accepted\(latency): stream \($0.stream ?? "?"), seq \($0.seq.map(String.init) ?? "?")\($0.duplicate == true ? " (duplicate)" : "")" }
                        steps.append(.init(title: "Publish test event", ok: true, detail: detail ?? "Accepted\(latency)"))
                    case .block(let reason):
                        if reason.isAuthentication { lastConnectionTestAuthFailure = Date() }
                        steps.append(.init(title: "Publish test event", ok: false, detail: Redactor.redact(reason.message, secrets: [active.credential.value])))
                    case .retry(_, let reason, _):
                        steps.append(.init(title: "Publish test event", ok: false, detail: Redactor.redact(reason, secrets: [active.credential.value])))
                    case .deadLetter(let reason):
                        steps.append(.init(title: "Publish test event", ok: false, detail: Redactor.redact(reason, secrets: [active.credential.value])))
                    case .cancelled:
                        steps.append(.init(title: "Publish test event", ok: false, detail: "Cancelled"))
                    }
                } catch {
                    steps.append(.init(title: "Publish test event", ok: false, detail: "Could not encode the event."))
                }
            } else if case .notConfigured(let why) = endpointBox.resolution {
                steps.append(.init(title: "Publish test event", ok: false, detail: why))
            }
        }
        lastConnectionTest = ConnectionTestResult(at: Date(), steps: steps)
    }

    // MARK: Diagnostics

    /// A redacted diagnostics report written to a temporary file for sharing.
    func exportDiagnostics() async -> URL? {
        await refreshStats()
        var secrets: [String] = []
        if case .ready(let active) = endpointBox.resolution { secrets.append(active.credential.value) }
        let report = DiagnosticsReport(
            generatedAt: Date(), producer: producer, installationId: installationId, settings: settings,
            credentialConfigured: credentialConfigured, secrets: secrets, capabilities: capabilities, delivery: delivery,
            queue: queue, counters: counters, recorder: recorderStatus, geocoding: geocodingStatus, storeNotes: storeNotes,
            log: recentLog)
        guard let data = try? report.jsonData() else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-exporter-diagnostics.json")
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            return url
        } catch {
            return nil
        }
    }
}
