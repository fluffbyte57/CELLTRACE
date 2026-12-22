import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Mode B: towers from public datasets or typed by hand. Independent of what this phone is using.
struct TowerLibraryView: View {
    @Environment(LocationMonitor.self) private var location
    @Environment(\.modelContext) private var context
    @Query(sort: \ReferenceTower.addedAt, order: .reverse) private var towers: [ReferenceTower]
    @State private var radiusKM = 25.0
    @AppStorage(Preferences.networkKey) private var networkText = ""
    @AppStorage("importsOwnNetworkOnly") private var ownNetworkOnly = false
    @State private var picksFile = false
    @State private var importing = false
    @State private var message: String?
    @State private var addsTower = false
    @State private var pendingDelete: String?

    private var sources: [(name: String, count: Int)] {
        Dictionary(grouping: towers, by: \.source).map { (name: $0.key, count: $0.value.count) }.sorted { $0.name < $1.name }
    }

    var body: some View {
        List {
            Section {
                Picker("Area to import", selection: $radiusKM) {
                    if location.fix != nil { ForEach([5.0, 10, 25, 50, 100], id: \.self) { Text("Within \(Int($0)) km of you").tag($0) } }
                    Text("Whole file").tag(0.0)
                }
                NetworkField(text: $networkText)
                if NetworkCode(networkText) != nil { Toggle("Import only this network", isOn: $ownNetworkOnly) }
                Button { picksFile = true } label: { HStack { Label("Import CSV", systemImage: "square.and.arrow.down"); if importing { Spacer(); ProgressView() } } }.disabled(importing)
                Button { addsTower = true } label: { Label("Add a tower by hand", systemImage: "plus") }
                if let message { Note(message) }
            } footer: {
                Text("Reads OpenCelliD files, or any CSV with latitude and longitude columns, up to 5,000 towers per import. The file is read on this iPhone and not uploaded." + (location.fix == nil ? " To import only nearby towers, open Overview first to get a position." : ""))
            }
            Section("Datasets") {
                if sources.isEmpty { Note("Nothing imported yet.") }
                ForEach(sources, id: \.name) { s in
                    HStack { Text(s.name); Spacer(); Text(s.count.formatted()).monospacedDigit().foregroundStyle(Theme.secondary) }
                        .swipeActions { Button("Delete") { pendingDelete = s.name }.tint(Theme.critical) }
                }
            }
            if !towers.isEmpty {
                Section {
                    ForEach(towers.prefix(100)) { t in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).font(.subheadline.weight(.medium))
                            Note(t.summary)
                            Text(CoordinateFormat.string(t.position, accuracy: nil)).font(.caption).monospacedDigit().foregroundStyle(Theme.secondary)
                        }
                    }
                } header: { Text("Towers") } footer: {
                    Text((towers.count > 100 ? "Showing the first 100. " : "") + "Positions in crowd-sourced datasets are usually estimated from where phones heard the cell, so they can be hundreds of metres out. Nothing here shows which tower is serving this phone.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("Tower library").navigationBarTitleDisplayMode(.inline)
        .onAppear { if location.fix == nil { radiusKM = 0 } }
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.commaSeparatedText, .plainText, .data]) { result in
            switch result {
            case .success(let url): Task { await load(url) }
            case .failure(let error): message = error.localizedDescription
            }
        }
        .sheet(isPresented: $addsTower) { ManualTowerSheet() }
        .confirmationDialog("Delete “\(pendingDelete ?? "")” and its towers?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { name in
            Button("Delete towers", role: .destructive) {
                do {
                    try context.delete(model: ReferenceTower.self, where: #Predicate<ReferenceTower> { $0.source == name })
                    try context.save()
                } catch { message = error.localizedDescription }
            }
        }
    }

    private func load(_ url: URL) async {
        importing = true
        defer { importing = false }
        let area = radiusKM > 0 ? location.fix.map { TowerDatasetImporter.Area(center: $0.point, radius: radiusKM * 1000) } : nil
        let name = url.lastPathComponent, network = ownNetworkOnly ? NetworkCode(networkText) : nil
        do {
            let r = try await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try TowerDatasetImporter.load(url: url, area: area, network: network)
            }.value
            try await Store.insert(r.towers, source: name, in: context.container)
            var parts = ["Imported \(r.towers.count.formatted()) towers from \(r.rowsRead.formatted()) rows."]
            if r.rowsOutsideArea > 0 { parts.append("\(r.rowsOutsideArea.formatted()) were outside the area.") }
            if r.rowsOtherNetwork > 0 { parts.append("\(r.rowsOtherNetwork.formatted()) were other networks.") }
            if r.rowsInvalid > 0 { parts.append("\(r.rowsInvalid.formatted()) had no usable coordinates.") }
            if r.truncated { parts.append("Stopped at the 5,000 limit, so this is incomplete. Choose a smaller area for full coverage.") }
            message = parts.joined(separator: " ")
        } catch { message = error.localizedDescription }
    }
}

private struct ManualTowerSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var latitude: Double?
    @State private var longitude: Double?
    @State private var radio = ""
    @State private var area: Int?
    @State private var cell: Int?
    @State private var failure: String?

    private var point: GeoPoint? {
        guard let latitude, let longitude else { return nil }
        let p = GeoPoint(latitude: latitude, longitude: longitude)
        return p.isValid ? p : nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Position") {
                    TextField("Name", text: $name)
                    TextField("Latitude", value: $latitude, format: .number.grouping(.never).precision(.fractionLength(0...7))).keyboardType(.numbersAndPunctuation)
                    TextField("Longitude", value: $longitude, format: .number.grouping(.never).precision(.fractionLength(0...7))).keyboardType(.numbersAndPunctuation)
                }
                Section("Optional") {
                    TextField("Radio technology", text: $radio)
                    TextField("TAC or LAC", value: $area, format: .number.grouping(.never)).keyboardType(.numberPad)
                    TextField("Cell ID", value: $cell, format: .number.grouping(.never)).keyboardType(.numberPad)
                }
                if let failure { Text(failure).foregroundStyle(Theme.critical) }
            }
            .navigationTitle("Add tower").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let point else { return }
                        var t = TowerRecord(position: point)
                        t.name = name.isEmpty ? nil : name
                        t.radio = radio.isEmpty ? nil : radio
                        t.areaCode = area
                        t.cellID = cell
                        context.insert(ReferenceTower(t, source: ReferenceTower.manualSource))
                        do { try context.save(); dismiss() } catch { failure = error.localizedDescription }
                    }
                    .disabled(point == nil)
                }
            }
        }
    }
}
