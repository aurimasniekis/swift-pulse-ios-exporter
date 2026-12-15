import PulseExporterCore
import SwiftUI

struct EventsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            countersSection
            Section("Queue") {
                NavigationLink("Queued and failed events") { QueueManagementView() }
                    .accessibilityIdentifier("events.queue")
            }
            recentDeliveriesSection
            recentEventsSection
        }
        .navigationTitle("Events")
        .refreshable { await model.refreshStats() }
        .task { await model.refreshStats() }
    }

    private var countersSection: some View {
        Section {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    Text("Session").font(.caption).foregroundStyle(.secondary)
                    Text("Lifetime").font(.caption).foregroundStyle(.secondary)
                }
                counterRow("Collected", model.recorderStatus.sessionRecorded, model.counters[.recorded])
                counterRow("Delivered", model.delivery.sessionDelivered, model.counters[.delivered])
                counterRow("Retried", model.delivery.sessionRetried, model.counters[.retried])
                counterRow("Failed", model.delivery.sessionDeadLettered, model.counters[.deadLettered])
                counterRow("Duplicates", model.delivery.sessionDuplicates, model.counters[.duplicates])
                counterRow("Not saved", model.recorderStatus.sessionRefused, model.counters[.refused])
            }
            .font(.callout.monospacedDigit())
            LabeledValue(label: "Queued now", value: "\(model.queue.pendingCount)")
            LabeledValue(label: "Session started", value: Format.age(model.sessionStartedAt))
        } header: {
            Text("Counters")
        } footer: {
            Text("“Duplicates” are events Pulse already had (same Idempotency-Key within its 2-minute window), typically after a retry.")
        }
    }

    private func counterRow(_ title: String, _ session: Int, _ lifetime: Int64) -> some View {
        GridRow {
            Text(title)
            Text("\(session)")
            Text("\(lifetime)")
        }
        .accessibilityElement(children: .combine)
    }

    private var recentDeliveriesSection: some View {
        Section("Recent delivery attempts") {
            if model.recentLog.isEmpty {
                Text("No attempts yet.").foregroundStyle(.secondary)
            }
            ForEach(model.recentLog.prefix(30)) { entry in
                if let eventId = entry.eventId {
                    NavigationLink { EventDetailView(eventId: eventId) } label: { logRow(entry) }
                } else {
                    logRow(entry)
                }
            }
        }
    }

    private func logRow(_ entry: DeliveryLogEntry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(entry.eventType ?? "—").font(.callout)
                Spacer()
                StatusBadge(text: entry.outcome.rawValue.replacingOccurrences(of: "_", with: " "), tone: tone(entry.outcome))
            }
            Text([entry.httpStatus.map { "HTTP \($0)" }, "\(entry.latencyMs) ms", entry.duplicate ? "duplicate" : nil, Format.age(entry.at)]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
            if let message = entry.message {
                Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
        }
    }

    private var recentEventsSection: some View {
        Section("Recorded this session") {
            if model.recentEvents.isEmpty {
                Text("Nothing recorded yet.").foregroundStyle(.secondary)
            }
            ForEach(model.recentEvents.prefix(50)) { event in
                NavigationLink {
                    EventDetailView(eventId: event.id, known: event.event)
                } label: {
                    HStack {
                        Text(event.type.rawValue).font(.callout.monospaced())
                        Spacer()
                        Text("#\(event.sequence) · \(Format.age(event.occurredAt))").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("event.row")
            }
        }
    }

    private func tone(_ outcome: DeliveryLogOutcome) -> StatusBadge.Tone {
        switch outcome {
        case .delivered: .good
        case .retrying, .cancelled: .warning
        case .deadLettered, .blocked: .bad
        }
    }
}

/// Paged lists of pending and failed events with the explicit actions the queue policy requires.
struct QueueManagementView: View {
    @Environment(AppModel.self) private var model
    @State private var status: QueueStatus = .pending
    @State private var items: [QueuedEventSummary] = []
    @State private var pageSize = 50
    @State private var confirmDeleteFailed = false
    @State private var confirmDeleteUnbound = false

    var body: some View {
        List {
            Picker("Show", selection: $status) {
                Text("Pending (\(model.queue.pendingCount))").tag(QueueStatus.pending)
                Text("Failed (\(model.queue.failedCount))").tag(QueueStatus.failed)
            }
            .pickerStyle(.segmented)

            if status == .failed, model.queue.failedCount > 0 {
                Section {
                    Button("Retry all failed events") { Task { await model.retryFailedEvents(); await load() } }
                    Button("Delete all failed events", role: .destructive) { confirmDeleteFailed = true }
                } footer: {
                    Text("Failed events were rejected by the server (for example too large or invalid). They are kept until you retry or delete them.")
                }
            }
            if status == .pending, model.queue.unboundCount > 0 {
                Section {
                    if model.currentFingerprint != nil {
                        Button("Send \(model.queue.unboundCount) events to the current endpoint") {
                            Task { await model.sendUnboundToCurrentEndpoint(); await load() }
                        }
                    }
                    Button("Delete \(model.queue.unboundCount) events", role: .destructive) { confirmDeleteUnbound = true }
                } header: {
                    Text("Recorded for another endpoint")
                } footer: {
                    Text("These events were recorded while a different endpoint (or none) was configured. They are never sent to a new endpoint without your decision.")
                }
            }

            Section {
                ForEach(items) { item in
                    NavigationLink { EventDetailView(eventId: item.id) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(item.type).font(.callout.monospaced())
                                Spacer()
                                Text("#\(item.sequence)").font(.caption).foregroundStyle(.secondary)
                            }
                            Text("\(Format.time(item.occurredAt)) · \(Format.bytes(item.bytes)) · \(item.attempts) attempts\(item.destination == model.currentFingerprint ? "" : " · other endpoint")")
                                .font(.caption).foregroundStyle(.secondary)
                            if let error = item.lastError { Text(error).font(.caption).foregroundStyle(.orange).lineLimit(3) }
                        }
                    }
                }
                if items.count == pageSize {
                    Button("Show more") { pageSize += 50; Task { await load() } }
                }
                if items.isEmpty { Text("Empty.").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Queue")
        .task(id: status) { await load() }
        .refreshable { await load() }
        .confirmationDialog("Delete all failed events?", isPresented: $confirmDeleteFailed, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await model.deleteFailedEvents(); await load() } }
        } message: {
            Text("They will not be sent. This cannot be undone.")
        }
        .confirmationDialog("Delete events recorded for another endpoint?", isPresented: $confirmDeleteUnbound, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await model.deleteUnboundEvents(); await load() } }
        } message: {
            Text("They will not be sent anywhere. This cannot be undone.")
        }
    }

    private func load() async {
        await model.refreshStats()
        items = (try? await model.store?.page(status: status, limit: pageSize, offset: 0)) ?? []
    }
}
