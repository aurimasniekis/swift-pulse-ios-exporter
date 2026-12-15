import MapKit
import PulseExporterCore
import SwiftUI
import UIKit

/// One event as it is (or was) sent: summary, queue status, delivery attempts, headers and the exact JSON body.
struct EventDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let eventId: UUID
    /// Content already in memory (events recorded this session); otherwise it is loaded from the queue.
    var known: TelemetryEvent?

    @State private var event: TelemetryEvent?
    @State private var queued: QueuedEventSummary?
    @State private var loaded = false
    @State private var copied = false
    @State private var confirmDelete = false

    var body: some View {
        List {
            if let event {
                summarySection(event)
                statusSection
                if !attempts.isEmpty { attemptsSection }
                if let point = event.payload.mapPoint { mapSection(point) }
                headersSection(event)
                payloadSection(event)
            } else if loaded {
                ContentUnavailableView(
                    "Event no longer on this device", systemImage: "tray",
                    description: Text("It was delivered or deleted before this app session, so its content is not kept."))
            } else {
                ProgressView()
            }
        }
        .navigationTitle(event?.type.rawValue ?? "Event")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let json {
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: json, preview: SharePreview(event?.type.rawValue ?? "Event"))
                }
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog("Delete this failed event?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task {
                    await model.deleteFailedEvent(id: eventId)
                    dismiss()
                }
            }
        } message: {
            Text("It will not be sent. This cannot be undone.")
        }
    }

    // MARK: Sections

    private func summarySection(_ event: TelemetryEvent) -> some View {
        Section("Event") {
            LabeledValue(label: "Type", value: event.type.rawValue)
            LabeledValue(label: "Sequence", value: event.sequence == 0 ? "0 (not queued)" : "#\(event.sequence)")
            LabeledValue(label: "Occurred", value: Self.preciseTime(event.occurredAt))
            LabeledValue(label: "Recorded", value: Self.preciseTime(event.recordedAt))
            VStack(alignment: .leading, spacing: 2) {
                Text("Event ID").font(.caption).foregroundStyle(.secondary)
                Text(PulseEventAdapter.idempotencyKey(event.id))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
        }
    }

    private var statusSection: some View {
        Section("Status") {
            if let queued {
                LabeledValue(label: "Queue", value: queued.status == .failed ? "Failed (kept)" : "Waiting to send")
                LabeledValue(label: "Attempts", value: "\(queued.attempts)")
                LabeledValue(label: "Size", value: Format.bytes(queued.bytes))
                if queued.destination != model.currentFingerprint {
                    Text("Recorded for another endpoint (or none): not sent until you decide in Queue.")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let error = queued.lastError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
                if queued.status == .failed {
                    Button("Retry this event") {
                        Task {
                            await model.retryFailedEvent(id: eventId)
                            await load()
                        }
                    }
                    Button("Delete this event", role: .destructive) { confirmDelete = true }
                }
            } else if let delivered = attempts.first(where: { $0.outcome == .delivered }) {
                LabeledValue(label: "Queue", value: "Delivered")
                LabeledValue(label: "Delivered", value: Format.age(delivered.at))
                if let seq = delivered.serverSequence {
                    LabeledValue(label: "Server sequence", value: "\(seq)" + (delivered.duplicate ? " (duplicate)" : ""))
                }
            } else {
                LabeledValue(label: "Queue", value: event?.sequence == 0 ? "Sent directly" : "Not in queue")
            }
        }
    }

    private var attemptsSection: some View {
        Section("Delivery attempts") {
            ForEach(attempts) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(entry.outcome.rawValue.replacingOccurrences(of: "_", with: " ")).font(.callout)
                        Spacer()
                        Text(Format.age(entry.at)).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(
                        [entry.httpStatus.map { "HTTP \($0)" }, "\(entry.latencyMs) ms", entry.duplicate ? "duplicate" : nil]
                            .compactMap { $0 }.joined(separator: " · ")
                    )
                    .font(.caption).foregroundStyle(.secondary)
                    if let message = entry.message {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func mapSection(_ point: EventMapPoint) -> some View {
        let center = CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
        let span = max((point.radiusM ?? 50) * 6, 300)
        return Section("Location") {
            Map(
                initialPosition: .region(MKCoordinateRegion(center: center, latitudinalMeters: span, longitudinalMeters: span)),
                interactionModes: []
            ) {
                if let radius = point.radiusM, radius > 0 {
                    MapCircle(center: center, radius: radius)
                        .foregroundStyle(.blue.opacity(0.12))
                        .stroke(.blue.opacity(0.5), lineWidth: 1)
                }
                Marker("", coordinate: center)
            }
            .frame(height: 180)
            .listRowInsets(EdgeInsets())
            LabeledValue(label: "Coordinates", value: Format.coordinate(point.latitude, point.longitude))
        }
    }

    private func headersSection(_ event: TelemetryEvent) -> some View {
        Section {
            ForEach(EventInspection.headers(event), id: \.name) { header in
                VStack(alignment: .leading, spacing: 2) {
                    Text(header.name).font(.caption).foregroundStyle(.secondary)
                    Text(header.value).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        } header: {
            Text("Headers")
        } footer: {
            Text("The credential header is added when sending and is never shown.")
        }
    }

    private func payloadSection(_ event: TelemetryEvent) -> some View {
        Section {
            if let json {
                Text(json)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("event.payload")
                Button(copied ? "Copied" : "Copy JSON", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = json
                    copied = true
                }
            } else {
                Text("The body could not be produced.").foregroundStyle(.secondary)
            }
        } header: {
            Text("Body")
        } footer: {
            Text("Pretty-printed; the request carries the same JSON on one line with sorted keys.")
        }
    }

    // MARK: Data

    private var json: String? { event.flatMap(EventInspection.prettyWireJSON) }

    private var attempts: [DeliveryLogEntry] {
        model.recentLog.filter { $0.eventId == eventId }
    }

    private func load() async {
        let record = try? await model.store?.record(id: eventId)
        queued = record?.summary
        event = record?.event ?? known ?? model.recentEvents.first(where: { $0.id == eventId })?.event
        loaded = true
    }

    private static func preciseTime(_ date: Date) -> String {
        date.formatted(
            .dateTime.year().month().day().hour().minute().second().secondFraction(.fractional(3)))
            + " (\(Format.age(date)))"
    }
}
