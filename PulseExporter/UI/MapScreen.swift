import CoreLocation
import MapKit
import PulseExporterCore
import SwiftUI

/// What the zone editor sheet should show.
struct ZoneEditorRequest: Identifiable {
    let id = UUID()
    var zone: Geozone
    var isNew: Bool
    /// False when the user still has to place the zone (search, coordinates or a tap on the editor's map).
    var hasCenter = true
    /// Where the editor's map starts when the zone has no center yet.
    var region: MKCoordinateRegion?
    /// Ask Apple Maps for a name when the editor opens (only if reverse geocoding is on).
    var suggestName = false

    static func edit(_ zone: Geozone) -> ZoneEditorRequest { ZoneEditorRequest(zone: zone, isNew: false) }
}

struct MapScreen: View {
    @Environment(AppModel.self) private var model
    // Deliberately no MapKit user-location features (`UserAnnotation`, `MapUserLocationButton`,
    // `.userLocation` camera): they run MapKit's own location manager, which ignores the app's background-indicator
    // setting and duplicates the app's tracking. The map shows the app's last recorded fix instead.
    @State private var position: MapCameraPosition = .automatic
    @State private var centeredOnce = false
    @State private var visibleRegion: MKCoordinateRegion?
    @State private var placingZone = false
    @State private var editor: ZoneEditorRequest?
    @State private var showZones = false

    var body: some View {
        MapReader { proxy in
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
                        Button {
                            editor = .edit(zone)
                        } label: {
                            Image(systemName: "mappin.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.white, zoneColor(zone))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Edit zone \(zone.name)")
                    }
                }
            }
            .mapControls {
                MapCompass()
                MapScaleView()
            }
            .onMapCameraChange(frequency: .onEnd) { context in visibleRegion = context.region }
            .onTapGesture(coordinateSpace: .local) { point in
                guard placingZone, let c = proxy.convert(point, from: .local) else { return }
                placingZone = false
                createZone(at: Coordinate(latitude: c.latitude, longitude: c.longitude), name: defaultZoneName, suggestName: true)
            }
        }
        .overlay(alignment: .top) {
            if placingZone { placementBanner }
        }
        .overlay(alignment: .topTrailing) {
            if !placingZone {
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
                    Button("Add zone on the map", systemImage: "hand.tap") { placingZone = true }
                        .accessibilityIdentifier("map.zones.place")
                    Button("Add zone at last fix", systemImage: "location.circle") { addZoneAtLastFix() }
                        .disabled(model.lastLocation == nil)
                    Button("New zone…", systemImage: "magnifyingglass") {
                        editor = ZoneEditorRequest(
                            zone: Geozone(name: defaultZoneName, latitude: 0, longitude: 0, radiusM: 200), isNew: true,
                            hasCenter: false, region: visibleRegion)
                    }
                    Divider()
                    Button("Manage zones", systemImage: "list.bullet") { showZones = true }
                } label: {
                    Label("Zones", systemImage: "circle.dashed")
                }
                .accessibilityIdentifier("map.zones")
            }
        }
        .sheet(item: $editor) { request in
            NavigationStack { ZoneEditorView(request: request) }
        }
        .sheet(isPresented: $showZones) {
            NavigationStack { ZonesListView() }
        }
    }

    private var placementBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "hand.tap")
            Text("Tap the map where the zone should be.")
                .font(.callout)
            Spacer(minLength: 0)
            Button("Cancel") { placingZone = false }
                .font(.callout.weight(.semibold))
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("map.placing")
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

    private func addZoneAtLastFix() {
        guard let loc = model.lastLocation else { return }
        // The latest geocoding result describes the last fix, so it is a ready-made suggestion.
        let known = model.resolvedPlace?.place?.name ?? model.resolvedPlace?.place?.shortAddress
        createZone(at: Coordinate(latitude: loc.latitude, longitude: loc.longitude), name: known ?? defaultZoneName, suggestName: known == nil)
    }

    private func createZone(at coordinate: Coordinate, name: String, suggestName: Bool) {
        editor = ZoneEditorRequest(
            zone: Geozone(name: name, latitude: coordinate.latitude, longitude: coordinate.longitude, radiusM: 200),
            isNew: true, suggestName: suggestName)
    }

    private var defaultZoneName: String { "Zone \(model.zones.count + 1)" }
}

struct ZonesListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var editor: ZoneEditorRequest?

    var body: some View {
        List {
            Section {
                if model.zones.isEmpty {
                    Text("No zones yet. Add one with +, or from the map.").foregroundStyle(.secondary)
                }
                ForEach(model.zones.sorted { $0.createdAt < $1.createdAt }) { zone in
                    Button { editor = .edit(zone) } label: {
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
                Text("Zones can be anywhere, including places you have not visited yet: the first time the app learns whether you are inside, it only records that, and the next crossing is reported. iOS monitors at most 20 zones per app, with a minimum useful radius of about 100 m. Background monitoring needs “Always” location access.")
            }
        }
        .navigationTitle("Geozones")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            ToolbarItem(placement: .primaryAction) {
                Button("Add zone", systemImage: "plus") {
                    let region = model.lastLocation.map {
                        MKCoordinateRegion(
                            center: CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude),
                            latitudinalMeters: 5_000, longitudinalMeters: 5_000)
                    }
                    editor = ZoneEditorRequest(
                        zone: Geozone(name: "Zone \(model.zones.count + 1)", latitude: 0, longitude: 0, radiusM: 200),
                        isNew: true, hasCenter: false, region: region)
                }
                .accessibilityIdentifier("zones.add")
            }
        }
        .sheet(item: $editor) { request in NavigationStack { ZoneEditorView(request: request) } }
    }
}

struct ZoneEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var zone: Geozone
    @State private var hasCenter: Bool
    @State private var nameEdited: Bool
    @State private var camera: MapCameraPosition
    @State private var visibleRegion: MKCoordinateRegion?
    @State private var query = ""
    @State private var results: [PlaceSearchResult] = []
    @State private var searching = false
    @State private var searchMessage: String?
    @State private var problems: [String] = []
    private let isNew: Bool
    private let shouldSuggestName: Bool

    init(request: ZoneEditorRequest) {
        _zone = State(initialValue: request.zone)
        _hasCenter = State(initialValue: request.hasCenter)
        _nameEdited = State(initialValue: !request.isNew)
        isNew = request.isNew
        shouldSuggestName = request.suggestName
        if request.hasCenter {
            _camera = State(initialValue: .region(Self.region(around: request.zone)))
        } else if let region = request.region {
            _camera = State(initialValue: .region(region))
        } else {
            _camera = State(initialValue: .automatic)
        }
    }

    var body: some View {
        Form {
            Section("Name") {
                TextField("Name", text: Binding(get: { zone.name }, set: { zone.name = $0; nameEdited = true }))
                    .accessibilityIdentifier("zone.name")
            }
            locationSection
            Section("Size") {
                VStack(alignment: .leading) {
                    Text("Radius: \(Format.metres(zone.radiusM))")
                    Slider(value: $zone.radiusM, in: Geozone.minRadiusM...5_000, step: 25) { Text("Radius") }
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
                .disabled(!hasCenter)
                .accessibilityIdentifier("zone.save")
            }
        }
        .task {
            if shouldSuggestName, hasCenter { await suggestName(for: zone.center) }
        }
    }

    private var locationSection: some View {
        Section {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search, or paste coordinates", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit(runSearch)
                    .accessibilityIdentifier("zone.search")
                if searching { ProgressView() }
            }
            ForEach(results) { result in
                Button {
                    choose(result)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.name).foregroundStyle(.primary)
                        if let subtitle = result.subtitle {
                            Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("zone.search.result")
            }
            if let searchMessage {
                Text(searchMessage).font(.caption).foregroundStyle(.secondary)
            }
            ZoneMapPicker(
                camera: $camera, center: hasCenter ? zone.center : nil, radiusM: zone.radiusM,
                onCameraChange: { visibleRegion = $0 }, onTap: { place(at: $0, suggest: true) }
            )
            .frame(height: 260)
            .listRowInsets(EdgeInsets())
            LabeledValue(label: "Center", value: hasCenter ? Format.coordinate(zone.latitude, zone.longitude) : "Not set")
                .accessibilityIdentifier("zone.center")
        } header: {
            Text("Location")
        } footer: {
            Text("Tap the map to place the center, search for a place or address, or paste coordinates or a map link. Searching sends what you type to Apple Maps.")
        }
    }

    private func runSearch() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        results = []
        if let coordinate = CoordinateParser.parse(text) {
            place(at: coordinate, suggest: true)
            recenter()
            searchMessage = nil
            query = ""
            return
        }
        searching = true
        searchMessage = nil
        let near = visibleRegion.map { Coordinate(latitude: $0.center.latitude, longitude: $0.center.longitude) }
            ?? model.lastLocation.map { Coordinate(latitude: $0.latitude, longitude: $0.longitude) }
        Task {
            defer { searching = false }
            do {
                results = try await PlaceSearch.search(text, near: near)
                if results.isEmpty { searchMessage = "No places found." }
            } catch let error as GeocodingError {
                switch error {
                case .offline: searchMessage = "Search needs a network connection."
                case .throttled: searchMessage = "Apple Maps is busy. Try again in a moment."
                case .cancelled: break
                case .failed: searchMessage = "Search failed. Try other words, or tap the map."
                }
            } catch {
                searchMessage = "Search failed. Try other words, or tap the map."
            }
        }
    }

    private func choose(_ result: PlaceSearchResult) {
        place(at: result.coordinate, suggest: false)
        if !nameEdited { zone.name = result.name }
        results = []
        query = ""
        recenter()
    }

    private func place(at coordinate: Coordinate, suggest: Bool) {
        zone.latitude = coordinate.latitude
        zone.longitude = coordinate.longitude
        hasCenter = true
        problems = []
        if suggest, !nameEdited {
            Task { await suggestName(for: coordinate) }
        }
    }

    private func suggestName(for coordinate: Coordinate) async {
        guard let name = await model.suggestedZoneName(at: coordinate),
            !nameEdited, zone.center == coordinate
        else { return }
        zone.name = name
    }

    private func recenter() {
        withAnimation { camera = .region(Self.region(around: zone)) }
    }

    private static func region(around zone: Geozone) -> MKCoordinateRegion {
        let span = max(zone.radiusM * 4, 600)
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: zone.latitude, longitude: zone.longitude),
            latitudinalMeters: span, longitudinalMeters: span)
    }
}

/// A small map for placing a zone: tap to set the center; the circle follows the radius.
struct ZoneMapPicker: View {
    @Binding var camera: MapCameraPosition
    var center: Coordinate?
    var radiusM: Double
    var onCameraChange: (MKCoordinateRegion) -> Void
    var onTap: (Coordinate) -> Void

    var body: some View {
        MapReader { proxy in
            Map(position: $camera) {
                if let center {
                    let c = CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude)
                    MapCircle(center: c, radius: radiusM)
                        .foregroundStyle(.purple.opacity(0.15))
                        .stroke(.purple, lineWidth: 2)
                    Marker("Zone center", coordinate: c).tint(.purple)
                }
            }
            .mapControls { MapScaleView() }
            .onMapCameraChange(frequency: .onEnd) { onCameraChange($0.region) }
            .onTapGesture(coordinateSpace: .local) { point in
                guard let c = proxy.convert(point, from: .local) else { return }
                onTap(Coordinate(latitude: c.latitude, longitude: c.longitude))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Map. Tap to place the zone center.")
        .accessibilityIdentifier("zone.map")
    }
}
