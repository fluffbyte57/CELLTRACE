import SwiftUI

struct ResearchView: View {
    var body: some View {
        NavigationStack {
            switch DebugLaunch.value("page") {
            case "solver": PositioningLabView()
            case "guide": PositioningGuideView()
            case "towers": TowerLibraryView()
            case "device": DeviceObservationsView()
            case "signal": SignalDistanceView()
            case "bluetooth": BluetoothView()
            case "more": MoreDataView()
            case "phone": PhoneDistanceView()
            case "identify": IdentifyTowerView()
            case "testphone": TestPhoneView()
            case "phonedetails": AndroidDetailsView(link: AndroidLink())
            case "phonelogs": AndroidLogsView(link: AndroidLink())
            case "find": FindDeviceView(device: .init(id: UUID(), name: "Simulated device"), surroundings: .room)
            default: menu
            }
        }
    }

    private var menu: some View {
        Screen(title: "Research") {
            link("Position solver", "Estimate a receiver's position from three or more towers and distances. Simulate, or enter your own.", "scope") { PositioningLabView() }
            link("Identify my tower", "Match your cell to a tower by its ID, or by how its signal changes from place to place.", "antenna.radiowaves.left.and.right.circle") { IdentifyTowerView() }
            link("Distance from signal", "A distance range from the signal strength or timing advance shown in Field Test.", "ruler") { SignalDistanceView() }
            link("iPhone distance", "Accurate distance to another iPhone running CellScope.", "arrow.left.and.right") { PhoneDistanceView() }
            link("Bluetooth finder", "Roughly how far away nearby Bluetooth devices are, and in which direction.", "wave.3.right") { BluetoothView() }
            link("Test phone", "Find your own second phone, get told when it turns on, and see which tower it uses.", "message") { TestPhoneView() }
            link("Get more cell data", "Signal bars, signal strength and cell ID that apps can't read by themselves.", "square.and.arrow.down") { MoreDataView() }
            link("Positioning methods", "Trilateration, triangulation, GPS, sector and network-based location, and how they differ.", "book") { PositioningGuideView() }
            link("Tower library", "Import a public dataset or enter towers by hand.", "antenna.radiowaves.left.and.right") { TowerLibraryView() }
            link("Your device observations", "What your recordings show about radio technology and place.", "iphone.gen3.radiowaves.left.and.right") { DeviceObservationsView() }
            link("Why this phone can't locate towers", "What a third-party app would need, and what iOS gives it.", "lock") { LimitsView() }
            link("API availability", "Every field, its source, and its status.", "checklist") { APICatalogView() }
        }
    }

    private func link<D: View>(_ title: String, _ text: String, _ icon: String, @ViewBuilder to: @escaping () -> D) -> some View {
        NavigationLink(destination: to) {
            Panel {
                HStack(spacing: 14) {
                    Image(systemName: icon).font(.title3).foregroundStyle(Theme.accent).frame(width: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.headline)
                        Note(text).multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").foregroundStyle(Theme.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

struct LimitsView: View {
    var body: some View {
        Screen(title: "Locating towers") {
            Panel(title: "What it would take") {
                Text("To place a phone from towers, or a tower from a phone, you need three things at the same moment:")
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. The identity of several cells, not just the serving one.")
                    Text("2. A range or angle to each, such as timing advance or arrival time differences.")
                    Text("3. The surveyed position of each antenna.")
                }.padding(.top, 8)
            }
            Panel(title: "What iOS gives an app") {
                Text("None of the three. An app learns the radio technology of each line, which line carries data, and on iOS 26 a coarse link grade. “LTE” is true of every LTE cell in the country, so it says nothing about direction or distance.")
            }
            Panel(title: "Why signal strength does not rescue it") {
                Text("Even with RSRP, received power depends on transmit power, antenna direction, buildings, terrain and your hand. The same reading can come from very different distances, so converting it to metres gives a wide range, not a distance. Distance from signal shows that range for one cell. It is never drawn as a tower position or used in the position solver.")
            }
            Panel(title: "What you can do instead") {
                Text("Read identifiers from Apple's Field Test screen, by typing them or from a screenshot, and add them to an observation. Identify my tower looks for the ID in your lists, remembers towers you link yourself, and compares signal readings from several places with the listed towers. An ID match is strong evidence. A signal match is only a probability, and the listed position may itself be an estimate.")
            }
        }
        .font(.subheadline)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Mode A: only what this phone really measured.
struct DeviceObservationsView: View {
    private struct Row: Identifiable {
        let raw: String?
        var count = 0
        var accuracies: [Double] = []
        var first = Date.distantFuture, last = Date.distantPast
        var id: String { raw ?? "none" }
    }

    @Environment(\.modelContext) private var context
    @State private var rows: [Row] = []
    @State private var changes: [ObservationRecord] = []
    @State private var loaded = false

    var body: some View {
        Screen(title: "Device observations") {
            Note("Everything here was measured by this iPhone. Positions are where the phone was when the reading was taken. They are not tower positions.")
            if !loaded { ProgressView().padding(40) }
            else if rows.isEmpty { Note("No recordings yet. Start one from Overview or Observations.") }
            else {
                Panel(title: "By radio technology") {
                    ForEach(rows) { r in
                        let tech = r.raw.map(RadioTechnology.init(rawValue:))
                        HStack(alignment: .top, spacing: 12) {
                            TechnologyTag(technology: tech)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tech?.name ?? "None reported").font(.subheadline.weight(.medium))
                                Note("\(r.first.formatted(date: .abbreviated, time: .shortened)) to \(r.last.formatted(date: .abbreviated, time: .shortened))")
                                if !r.accuracies.isEmpty { Note("Median GPS accuracy ± \(Fmt.metres(r.accuracies.sorted()[r.accuracies.count / 2]))") }
                            }
                            Spacer()
                            Text(r.count.formatted()).font(.subheadline).monospacedDigit()
                        }
                        .padding(.vertical, 8)
                    }
                }
                Panel(title: "Where the network changed") {
                    if changes.isEmpty { Note("No network changes with a position have been recorded.") }
                    ForEach(changes) { r in
                        NavigationLink { ObservationDetailView(record: r) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.changeSummary ?? "").font(.subheadline)
                                if let p = r.point { Note("\(CoordinateFormat.string(p, accuracy: r.horizontalAccuracy)), \(r.timestamp.formatted(date: .abbreviated, time: .shortened))") }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let records = await Store.allRecords(in: context.container)
            var map: [String?: Row] = [:]
            for r in records {
                var row = map[r.radioTechnology] ?? Row(raw: r.radioTechnology)
                row.count += 1
                row.first = min(row.first, r.timestamp)
                row.last = max(row.last, r.timestamp)
                if let a = r.horizontalAccuracy { row.accuracies.append(a) }
                map[r.radioTechnology] = row
            }
            rows = map.values.sorted { $0.count > $1.count }
            changes = Array(records.filter { $0.trigger == .networkChange && $0.point != nil }.suffix(50).reversed())
            loaded = true
        }
    }
}
