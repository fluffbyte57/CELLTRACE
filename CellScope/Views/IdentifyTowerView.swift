import MapKit
import SwiftData
import SwiftUI

/// Which tower is this phone using? Answers from the user's own Field Test readings and tower lists.
struct IdentifyTowerView: View {
    @Environment(LocationMonitor.self) private var location
    @Environment(ObservationLogger.self) private var logger
    @Environment(\.modelContext) private var context
    @AppStorage(Preferences.networkKey) private var networkText = ""
    @State private var reading = FieldTestReading()
    /// The reading already stored, so pressing the button twice does not store it twice.
    @State private var stored: FieldTestReading?
    /// Where the shown reading was taken.
    @State private var place: GeoPoint?
    @State private var identity: TowerIdentity?
    @State private var working = false
    @State private var failure: String?
    @State private var choosesTower = false

    private var isNew: Bool { reading != stored }

    var body: some View {
        Form {
            Section {
                FieldTestEntry(reading: $reading)
                NetworkField(text: $networkText)
            } header: { Text("Serving cell, from Field Test") } footer: {
                Text("Dial *3001#12345# in Phone, open the serving cell pages and take screenshots, then read them here before you move. Your position is saved with each new reading.")
            }
            Section {
                Button { Task { await identify() } } label: {
                    HStack { Label(isNew ? "Save and identify" : "Identify", systemImage: "scope"); if working { Spacer(); ProgressView() } }
                }
                .disabled(working || reading.cellID == nil || !reading.problems.isEmpty)
                if isNew, location.recentFix == nil { Note(location.isAuthorized ? "Waiting for a position." : "Without location access, distance and signal pattern are not available.") }
                if let failure { Text(failure).font(.footnote).foregroundStyle(Theme.critical) }
            }
            if let identity {
                Section("Result") { TowerIdentityResult(identity: identity, phone: place) }
                if identity.site != nil {
                    Section {
                        Button { choosesTower = true } label: { Label("Link this cell to a tower", systemImage: "link") }
                    } footer: {
                        Text("Do this when you know the tower, for example because you are standing next to it. CellScope then recognises every sector of it.")
                    }
                }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.background)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Identify my tower").navigationBarTitleDisplayMode(.inline)
        .onAppear { location.isNeeded = true }
        .onDisappear { location.isNeeded = false }
        .onChange(of: reading) { identity = nil }
        .task {
            #if DEBUG
            if DebugLaunch.value("example") != nil { try? insertExample() }
            #endif
            await fillIn()
        }
        .sheet(isPresented: $choosesTower) {
            LinkTowerSheet(reading: reading, nearby: identity?.nearby ?? [], here: location.recentFix) { Task { await resolve() } }
        }
    }

    private func fillIn() async {
        guard reading.isEmpty, let last = await Store.allRecords(in: context.container).last(where: { $0.fieldTest?.cellID != nil }), reading.isEmpty else { return }
        reading = last.fieldTest ?? reading
        stored = reading
        place = last.point
        await resolve()
    }

    #if DEBUG
    /// Invented towers and readings on the test network 001-01, for the CI screenshot.
    private func insertExample() throws {
        networkText = "001-01"
        let frame = LocalFrame(origin: GeoPoint(latitude: 41.503, longitude: -99.895)), source = "Simulated example"
        for (i, p) in [(900.0, 700.0), (-1500, 300), (400, -1800), (2200, -500)].enumerated() {
            context.insert(ReferenceTower(TowerRecord(name: "Simulated tower \(i + 1)", position: frame.toGeo(x: p.0, y: p.1)), source: source))
        }
        context.insert(ReferenceTower(TowerRecord(name: "Simulated cell", position: frame.toGeo(x: 980, y: 640), radio: "LTE", mcc: 1, mnc: 1, areaCode: 7, cellID: 4242 << 8 | 2), source: source))
        for (x, y) in [(0.0, 0.0), (600, 100), (1300, 300), (1500, 1100), (700, 1500), (-300, 900), (1100, 900), (300, 500)] {
            let r = FieldTestReading(cellID: 4242 << 8 | 1, areaCode: 7, rsrp: (-11 - 33 * log10(max(30, hypot(x - 900, y - 700)))).rounded(), band: "B66")
            let l = CLLocation(coordinate: frame.toGeo(x: x, y: y).coordinate, altitude: 0, horizontalAccuracy: 8, verticalAccuracy: -1, timestamp: .now)
            try logger.log(r, at: LocationFix(l))
        }
    }
    #endif

    private func identify() async {
        failure = nil
        if isNew {
            let fix = location.recentFix
            do { try logger.log(reading, at: fix) } catch { failure = error.localizedDescription; return }
            stored = reading
            place = fix?.point
        }
        await resolve()
    }

    private func resolve() async {
        working = true
        defer { working = false }
        let asked = reading
        let result = await TowerIdentity.resolve(asked, phone: place, network: NetworkCode(networkText), in: context.container)
        if asked == reading { identity = result }
    }
}

/// Shows the evidence, strongest first, and never presents the nearest tower as the answer.
struct TowerIdentityResult: View {
    let identity: TowerIdentity
    let phone: GeoPoint?

    var body: some View {
        if let m = identity.match {
            VStack(alignment: .leading, spacing: 4) {
                Text(m.name ?? identity.site?.title ?? "Listed tower").font(.title3.weight(.semibold))
                if let away = away(m.position) { Text(away).monospacedDigit() }
                Label(m.evidence.title, systemImage: m.evidence >= .sameSite ? "checkmark.seal" : "questionmark.circle")
                    .font(.footnote).foregroundStyle(m.evidence >= .sameSite ? Theme.good : Theme.caution)
                ForEach(cautions(m), id: \.self) { Note($0) }
            }
            .accessibilityElement(children: .combine)
        } else if let site = identity.site {
            VStack(alignment: .leading, spacing: 4) {
                Text(site.title).font(.headline)
                Note("None of your listed towers has this ID. FCC site lists contain no cell IDs, so link the tower once or import an OpenCelliD file.")
            }
        } else { Note("This cell ID cannot be split into a site and a sector.") }

        if let result = identity.pattern {
            VStack(alignment: .leading, spacing: 4) {
                if let g = identity.guess {
                    Text("\(g.probability >= 0.7 ? "Probably" : "Possibly") \(g.place.name)").font(.headline)
                    if let away = away(g.place.position) { Text(away).monospacedDigit() }
                    Text("\(Int((g.probability * 100).rounded()))% from signal pattern, estimated").font(.footnote).foregroundStyle(Theme.caution)
                } else {
                    Text("Signal pattern is not conclusive").font(.headline)
                    Note("No listed tower stands out. It may not be in your lists.")
                }
                Note("The circle is where your \(result.places) places suggest the antenna is, within about \(Fmt.rough(result.radius)). The area is estimated, not measured.")
            }
        } else if identity.site != nil {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: min(1, Double(identity.placesRecorded) / Double(SignalPattern.placesNeeded)))
                Note(identity.needsMoreSpread
                     ? "Your readings are too close together to work out the tower. Spread them over at least \(Int(SignalPattern.spanNeeded)) m."
                     : "\(identity.placesRecorded) of \(SignalPattern.placesNeeded) places recorded with cell ID and RSRP. More places let CellScope work out which tower fits the signal, even without an ID match.")
            }
        }
        if identity.match != nil || identity.pattern != nil { map }
    }

    private var map: some View {
        Map(interactionModes: [.pan, .zoom]) {
            if let phone { Marker("Reading", systemImage: "iphone", coordinate: phone.coordinate).tint(Theme.accent) }
            if let m = identity.match { Marker("ID match", systemImage: "antenna.radiowaves.left.and.right", coordinate: m.position.coordinate).tint(Theme.good) }
            if let g = identity.guess { Marker("Signal pattern", systemImage: "antenna.radiowaves.left.and.right", coordinate: g.place.position.coordinate).tint(Theme.caution) }
            if let r = identity.pattern { MapCircle(center: r.estimate.coordinate, radius: r.radius).foregroundStyle(Theme.caution.opacity(0.12)).stroke(Theme.caution.opacity(0.7), lineWidth: 1) }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted))
        .frame(height: 240).listRowInsets(EdgeInsets())
        .accessibilityLabel("Map of the reading and the tower positions above")
    }

    private func cautions(_ m: TowerIdentifier.Match) -> [String] {
        var c: [String] = []
        if m.evidence == .likelySite { c.append("5G site numbers vary in length between carriers, so this could be a neighbouring site.") }
        if m.networkUnknown { c.append("The network was not checked. Cell IDs repeat between carriers, so enter your network code and use a list that includes one.") }
        if m.areaDiffers { c.append("The area code differs from the list. The carrier may have renumbered it.") }
        if m.records > 1, m.disagreement > 100 { c.append("Averaged from \(m.records) records up to \(Fmt.rough(m.disagreement)) from this point.") }
        if m.evidence != .taught { c.append("Positions in crowd-sourced lists are estimates, not surveys.") }
        return c
    }

    private func away(_ p: GeoPoint) -> String? {
        guard let phone else { return nil }
        let v = LocalFrame(origin: phone).toLocal(p), names = ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"]
        let step = Int((atan2(v.x, v.y) / (.pi / 4)).rounded())
        return "\(Fmt.rough(max(1, phone.distance(to: p)))) \(names[(step + 8) % 8]) of the reading"
    }
}

private struct LinkTowerSheet: View {
    let reading: FieldTestReading
    let nearby: [TowerIdentity.Place]
    let here: LocationFix?
    let onLink: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Preferences.networkKey) private var networkText = ""
    @State private var name = ""
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                if let here {
                    Section {
                        TextField("Name for this tower", text: $name)
                        Button("I am standing at the tower") { link(name.isEmpty ? "Tower linked \(Date.now.formatted(date: .abbreviated, time: .omitted))" : name, here.point) }
                    } footer: { Text("Uses your position now, accurate to about \(Fmt.metres(here.horizontalAccuracy)).") }
                }
                Section {
                    if nearby.isEmpty { Note("No listed towers near this reading. Import a list in Tower library.") }
                    ForEach(nearby) { p in
                        Button { link(p.name, p.position) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).foregroundStyle(.white)
                                if let d = p.distance { Note("\(Fmt.rough(max(1, d))) from the reading") }
                            }
                        }
                    }
                } header: { Text("Listed towers, nearest first") } footer: {
                    Text("The nearest tower is often not the one in use. Choose one only if you have another reason to know.")
                }
                if let failure { Text(failure).foregroundStyle(Theme.critical) }
            }
            .navigationTitle("Link to a tower").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func link(_ name: String, _ position: GeoPoint) {
        do {
            try ReferenceTower.link(reading, name: name, at: position, network: NetworkCode(networkText), in: context)
            onLink()
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}
