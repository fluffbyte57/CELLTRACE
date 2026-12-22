import MapKit
import SwiftData
import SwiftUI

/// Drawable form of a session, thinned so that long recordings stay smooth.
struct Trail: Sendable {
    struct Marker: Identifiable, Sendable {
        let id: UUID
        let point: GeoPoint
        let technology: RadioTechnology?
        let record: ObservationRecord
    }

    var segments: [[GeoPoint]] = []
    var markers: [Marker] = []
    var hidden = 0

    init() {}

    init(_ records: [ObservationRecord], markerLimit: Int = 150) {
        let located = records.filter { $0.point != nil }
        // A pause breaks the line: movement during it was not observed.
        for r in located {
            guard let p = r.point else { continue }
            if segments.isEmpty || r.trigger == .resumed { segments.append([]) }
            if segments[segments.count - 1].last != p { segments[segments.count - 1].append(p) }
        }
        // Keep every notable observation if possible, then fill with evenly spaced ordinary ones.
        let notable = located.filter { $0.trigger != .movement && $0.trigger != .heartbeat }
        let ordinary = located.filter { $0.trigger == .movement || $0.trigger == .heartbeat }
        let kept = Self.thin(notable, to: markerLimit)
        let shown = kept + Self.thin(ordinary, to: markerLimit - kept.count)
        markers = shown.compactMap { r in r.point.map { Marker(id: r.id, point: $0, technology: r.technology, record: r) } }
        hidden = located.count - markers.count
    }

    private static func thin(_ r: [ObservationRecord], to n: Int) -> [ObservationRecord] {
        guard n > 0 else { return [] }
        guard r.count > n else { return r }
        return (0..<n).map { r[$0 * r.count / n] }
    }
}

struct MapView: View {
    private enum Selection: Hashable { case observation(UUID), tower(UUID) }
    /// Where the user's second phone was last known to be.
    private struct PhonePlace {
        var center: GeoPoint
        var radius: Double
        var isEstimate: Bool
        var date: Date

        init?(_ r: TestPhoneReport?) {
            guard let r else { return nil }
            date = r.sent ?? r.received
            if let p = r.position {
                (center, radius, isEstimate) = (p, max(5, r.accuracy ?? 5), false)
            } else if let e = r.estimate {
                (center, radius, isEstimate) = (e.center, e.radius, true)
            } else { return nil }
        }

        var title: String {
            let age = date.formatted(.relative(presentation: .named))
            return isEstimate ? "Test phone, estimated, \(age)" : "Test phone, \(age)"
        }
        var color: Color { isEstimate ? Theme.caution : Theme.good }
    }

    private struct TrailKey: Hashable { var session: UUID?, count: Int }

    @Environment(AppModel.self) private var model
    @Environment(LocationMonitor.self) private var location
    @Environment(ObservationLogger.self) private var logger
    @Environment(\.modelContext) private var context
    @Query(sort: \RecordingSession.startedAt, order: .reverse) private var sessions: [RecordingSession]

    @State private var camera = MapCameraPosition.userLocation(fallback: .automatic)
    @State private var chosen: UUID?
    @State private var trail = Trail()
    @State private var towers: [ReferenceTower] = []
    @State private var towersInView = 0
    @State private var region: MKCoordinateRegion?
    @State private var selection: Selection?
    @State private var showsTrail = true
    @State private var showsObservations = true
    @State private var showsTowers = true
    @State private var showsPhone = true

    private var phonePlace: PhonePlace? { PhonePlace(model.testPhone.reports.first) }
    private var sessionID: UUID? { chosen ?? logger.session?.id ?? sessions.first?.id }

    var body: some View {
        NavigationStack {
            Map(position: $camera, selection: $selection) {
                positionLayer
                trailLayer
                observationLayer
                towerLayer
                phoneLayer
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted))
            .mapControls { MapUserLocationButton(); MapCompass(); MapScaleView() }
            .onMapCameraChange(frequency: .onEnd) { region = $0.region; loadTowers() }
            .onAppear { loadTowers() }
            .onChange(of: showsTowers) { loadTowers() }
            .task(id: TrailKey(session: sessionID, count: sessionID == logger.session?.id ? logger.count : 0)) {
                guard let sessionID else { trail = Trail(); return }
                let records = await Store.records(for: sessionID, in: context.container)
                if !Task.isCancelled { trail = Trail(records) }
            }
            .overlay(alignment: .bottomTrailing) { phoneButton }
            .safeAreaInset(edge: .bottom) { footer }
            .navigationTitle("Map").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Toggle("Trail", isOn: $showsTrail)
                        Toggle("Observations", isOn: $showsObservations)
                        Toggle("Imported towers", isOn: $showsTowers)
                        Toggle("Test phone", isOn: $showsPhone)
                    } label: { Label("Layers", systemImage: "square.3.layers.3d") }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Session", selection: $chosen) {
                            Text("Latest session").tag(UUID?.none)
                            ForEach(sessions.prefix(30)) { Text($0.name).tag(UUID?.some($0.id)) }
                        }
                    } label: { Label("Session", systemImage: "clock.arrow.circlepath") }
                }
            }
        }
    }

    @MapContentBuilder private var positionLayer: some MapContent {
        if let f = location.fix {
            MapCircle(center: f.point.coordinate, radius: f.horizontalAccuracy)
                .foregroundStyle(Theme.accent.opacity(0.12)).stroke(Theme.accent.opacity(0.6), lineWidth: 1)
        }
        if location.isAuthorized { UserAnnotation() }
    }

    @MapContentBuilder private var trailLayer: some MapContent {
        if showsTrail {
            ForEach(Array(trail.segments.enumerated()), id: \.offset) { _, s in
                MapPolyline(coordinates: s.map(\.coordinate)).stroke(Theme.accent, lineWidth: 2)
            }
        }
    }

    @MapContentBuilder private var observationLayer: some MapContent {
        if showsObservations {
            ForEach(trail.markers) { m in
                Annotation("", coordinate: m.point.coordinate) { TechnologyTag(technology: m.technology) }
                    .tag(Selection.observation(m.id))
            }
        }
    }

    @MapContentBuilder private var towerLayer: some MapContent {
        if showsTowers {
            ForEach(towers) { t in
                Annotation(t.title, coordinate: t.position.coordinate) { TowerGlyph() }.tag(Selection.tower(t.id))
            }
        }
    }

    @MapContentBuilder private var phoneLayer: some MapContent {
        if showsPhone, let p = phonePlace {
            MapCircle(center: p.center.coordinate, radius: p.radius)
                .foregroundStyle(p.color.opacity(0.12)).stroke(p.color.opacity(0.7), lineWidth: 1)
            // An estimate is an area, so its middle gets a label and not a pin that looks exact.
            if p.isEstimate {
                Annotation(p.title, coordinate: p.center.coordinate) { Image(systemName: "questionmark.circle.fill").foregroundStyle(p.color) }
            } else {
                Marker(p.title, systemImage: "iphone", coordinate: p.center.coordinate).tint(p.color)
            }
        }
    }

    @ViewBuilder private var phoneButton: some View {
        if let p = phonePlace {
            Button {
                showsPhone = true
                let across = max(400, p.radius * 3)
                withAnimation { camera = .region(MKCoordinateRegion(center: p.center.coordinate, latitudinalMeters: across, longitudinalMeters: across)) }
            } label: {
                Label("Test phone", systemImage: "scope").font(.subheadline.weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 10).background(Theme.panel, in: Capsule())
            }
            .padding(14)
            .accessibilityHint("Moves the map to the test phone")
        }
    }

    @ViewBuilder private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch selection {
            case .observation(let id):
                if let r = trail.markers.first(where: { $0.id == id })?.record {
                    Text("\(r.technology?.name ?? "No radio reported"), \(Fmt.time(r.timestamp))").font(.subheadline.weight(.medium))
                    Note([r.trigger.title, r.changeSummary, r.horizontalAccuracy.map { "± \(Fmt.metres($0))" }].compactMap { $0 }.joined(separator: ". "))
                    Note("Where the phone was, not where the tower is.")
                }
            case .tower(let id):
                if let t = towers.first(where: { $0.id == id }) {
                    Text(t.title).font(.subheadline.weight(.medium))
                    Note(t.summary)
                    Note("From \(t.source). Not known to be serving this phone.")
                }
            case nil:
                if !location.isAuthorized { LocationAccessPrompt() }
                else if let f = location.fix {
                    Text(CoordinateFormat.string(f.point, accuracy: f.horizontalAccuracy)).font(.subheadline).monospacedDigit()
                    Note("Accuracy ± \(Fmt.metres(f.horizontalAccuracy))" + (trail.hidden > 0 ? ". \(trail.hidden) observations thinned from view." : ""))
                } else { Note("Waiting for a fix") }
                if showsTowers, towersInView > towers.count { Note("Showing \(towers.count) of \(towersInView) towers here. Zoom in to see more.") }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.panel.opacity(0.95))
    }

    /// Loads only the towers in view, so large datasets stay in the database.
    private func loadTowers() {
        guard showsTowers, let r = region else { towers = []; towersInView = 0; return }
        let south = r.center.latitude - r.span.latitudeDelta / 2, north = r.center.latitude + r.span.latitudeDelta / 2
        let west = r.center.longitude - r.span.longitudeDelta / 2, east = r.center.longitude + r.span.longitudeDelta / 2
        var d = FetchDescriptor<ReferenceTower>(predicate: #Predicate<ReferenceTower> {
            $0.latitude >= south && $0.latitude <= north && $0.longitude >= west && $0.longitude <= east
        })
        towersInView = (try? context.fetchCount(d)) ?? 0
        d.fetchLimit = 150
        towers = (try? context.fetch(d)) ?? []
    }
}

struct TowerGlyph: View {
    var body: some View {
        Image(systemName: "antenna.radiowaves.left.and.right")
            .font(.caption).foregroundStyle(.black).padding(5)
            .background(.white, in: RoundedRectangle(cornerRadius: 4))
    }
}

extension ReferenceTower {
    var summary: String {
        var parts: [String] = []
        if let radio { parts.append(radio) }
        if let mcc, let mnc { parts.append("network \(mcc)-\(mnc)") }
        if let areaCode { parts.append("area \(String(areaCode))") }
        if let cellID { parts.append("cell \(String(cellID))") }
        if let pci { parts.append("PCI \(pci)") }
        if let range { parts.append("range estimate \(Fmt.metres(range))") }
        if let averageSignal { parts.append("average signal \(averageSignal.formatted()) dBm") }
        if let samples { parts.append("\(samples) samples") }
        return parts.isEmpty ? "No identifiers in this record" : parts.joined(separator: ", ")
    }
}
