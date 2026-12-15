import CoreLocation
import MapKit
import PulseExporterCore
import SwiftUI

struct MapScreen: View {
    @Environment(AppModel.self) private var model
    // Deliberately no MapKit user-location features (`UserAnnotation`, `MapUserLocationButton`,
    // `.userLocation` camera): they run MapKit's own location manager, which ignores the app's background-indicator
    // setting and duplicates the app's tracking. The map shows the app's last recorded fix instead.
    @State private var position: MapCameraPosition = .automatic
    @State private var centeredOnce = false
    @State private var editingZone: Geozone?
    @State private var showZones = false

    var body: some View {
        Map(position: $position) {
            if let loc = model.lastLocation {
                let center = CLLocationCoordinate2D(latitude: loc.latitude, longitude: loc.longitude)
                MapCircle(center: center, radius: max(loc.horizontalAccuracyM, 5))
                    .foregroundStyle(.blue.opacity(0.12))
                    .stroke(.blue.opacity(0.5), lineWidth: 1)
                Annotation("Last fix", coordinate: center, anchor: .center) {
                    Circle()
                        .fill(.blue)
                        .frame(width: 14, height: 14)
                        .overlay(Circle().stroke(.white, lineWidth: 3))
                        .shadow(radius: 2)
                        .accessibilityLabel("Last recorded location")
                }
                .annotationTitles(.hidden)
            }
            if model.trail.count > 1 {
                MapPolyline(coordinates: model.trail.map { CLLocationCoordinate2D(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) })
                    .stroke(.blue, lineWidth: 3)
            }
            ForEach(model.zones) { zone in
                let center = CLLocationCoordinate2D(latitude: zone.latitude, longitude: zone.longitude)
                MapCircle(center: center, radius: zone.radiusM)
                    .foregroundStyle(zoneColor(zone).opacity(0.15))
                    .stroke(zoneColor(zone), lineWidth: 2)
                Annotation(zone.name, coordinate: center) {
                    Image(systemName: "mappin.circle.fill").foregroundStyle(zoneColor(zone))
                }
            }
        }
        .mapControls {
            MapCompass()
            MapScaleView()
        }
        .overlay(alignment: .topTrailing) {
            Button {
                centerOnLastFix()
            } label: {
                Image(systemName: "location.fill")
                    .padding(10)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.circle)
            .disabled(model.lastLocation == nil)
            .accessibilityLabel("Center on last recorded location")
            .padding()
        }
        .onAppear {
            if !centeredOnce { centerOnLastFix() }
        }
        .safeAreaInset(edge: .bottom) { infoCard }
        .navigationTitle("Map")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Add zone at current location", systemImage: "plus.circle") { addZone() }
                        .disabled(model.lastLocation == nil)
                    Button("Manage zones", systemImage: "list.bullet") { showZones = true }
                } label: {
                    Label("Zones", systemImage: "circle.dashed")
                }
                .accessibilityIdentifier("map.zones")
            }
        }
        .sheet(item: $editingZone) { zone in
            NavigationStack { ZoneEditorView(zone: zone, isNew: !model.zones.contains { $0.id == zone.id }) }
        }
        .sheet(isPresented: $showZones) {
            NavigationStack { ZonesListView() }
        }
    }

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let loc = model.lastLocation {
                Text(Format.coordinate(loc.latitude, loc.longitude)).font(.callout.monospacedDigit())
                Text("± \(Format.metres(loc.horizontalAccuracyM)) · \(Format.age(model.lastLocationAt))")
                    .font(.caption).foregroundStyle(.secondary)
                AddressSummary().font(.caption)
            } else {
                Text(model.settings.collectionEnabled ? "Waiting for a location fix…" : "Collection is off").font(.callout)
            }
            Text("Trail shows the last \(model.trail.count) points recorded this session (memory only).")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private func zoneColor(_ zone: Geozone) -> Color {
        guard zone.enabled else { return .gray }
        switch zone.lastState {
        case .inside: return .green
        case .outside: return .orange
        case .unknown: return .purple
        }
    }

    private func centerOnLastFix() {
        guard let loc = model.lastLocation else { return }
        centeredOnce = true
        withAnimation {
            position = .region(
                MKCoordinateRegion(
                    center: CLLocationCoordinate2D(latitude: loc.latitude, longitude: loc.longitude),
                    latitudinalMeters: 1_000, longitudinalMeters: 1_000))
        }
    }

    private func addZone() {
        guard let loc = model.lastLocation else { return }
        editingZone = Geozone(name: suggestedName, latitude: loc.latitude, longitude: loc.longitude, radiusM: 200)
    }

    /// Optional suggestion from the latest geocoding result; always editable, never required.
    private var suggestedName: String {
        model.resolvedPlace?.place?.name ?? model.resolvedPlace?.place?.shortAddress ?? "Zone \(model.zones.count + 1)"
    }
}

struct ZonesListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Geozone?

    var body: some View {
        List {
            Section {
                if model.zones.isEmpty {
                    Text("No zones yet. Add one from the map at your current location.").foregroundStyle(.secondary)
                }
                ForEach(model.zones.sorted { $0.createdAt < $1.createdAt }) { zone in
                    Button { editing = zone } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(zone.name).foregroundStyle(.primary)
                                Spacer()
                                Text(zone.lastState.title).font(.caption).foregroundStyle(.secondary)
                            }
                            Text("\(Format.metres(zone.radiusM)) · \(model.zoneStatuses[zone.id]?.label ?? "Pending")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { offsets in
                    let sorted = model.zones.sorted { $0.createdAt < $1.createdAt }
                    for index in offsets { Task { await model.deleteZone(sorted[index].id) } }
                }
            } footer: {
                Text("iOS monitors at most 20 zones per app, with a minimum useful radius of about 100 m. Entry and exit are reported by the system and can be delayed by minutes or trigger a little outside the boundary. Background monitoring needs “Always” location access.")
            }
        }
        .navigationTitle("Geozones")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .sheet(item: $editing) { zone in NavigationStack { ZoneEditorView(zone: zone, isNew: false) } }
    }
}

struct ZoneEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var zone: Geozone
    var isNew: Bool
    @State private var problems: [String] = []

    var body: some View {
        Form {
            Section("Zone") {
                TextField("Name", text: $zone.name).accessibilityIdentifier("zone.name")
                LabeledValue(label: "Center", value: Format.coordinate(zone.latitude, zone.longitude))
                VStack(alignment: .leading) {
                    Text("Radius: \(Format.metres(zone.radiusM))")
                    Slider(value: $zone.radiusM, in: 100...2000, step: 25) { Text("Radius") }
                }
            }
            Section("Report") {
                Toggle("Entry", isOn: $zone.notifyOnEntry)
                Toggle("Exit", isOn: $zone.notifyOnExit)
                Toggle("Enabled", isOn: $zone.enabled)
            }
            if !problems.isEmpty {
                Section { ForEach(problems, id: \.self) { Text($0).foregroundStyle(.red) } }
            }
            if !isNew {
                Section {
                    Text(zone.id.uuidString.lowercased())
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                        .accessibilityIdentifier("zone.id")
                    Button("Copy zone ID") { UIPasteboard.general.string = zone.id.uuidString.lowercased() }
                } header: {
                    Text("Zone ID")
                } footer: {
                    Text("Sent as zone_id in zone.transition events; use it to match this zone on the server.")
                }
                Section {
                    Button("Delete zone", role: .destructive) {
                        Task {
                            await model.deleteZone(zone.id)
                            dismiss()
                        }
                    }
                }
            }
        }
        .navigationTitle(isNew ? "New zone" : "Edit zone")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    Task {
                        let result = await model.saveZone(zone)
                        if result.isEmpty { dismiss() } else { problems = result.map(\.message) }
                    }
                }
            }
        }
    }
}
