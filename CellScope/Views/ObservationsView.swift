import Charts
import SwiftData
import SwiftUI

struct ObservationsView: View {
    @Environment(ObservationLogger.self) private var logger
    @Query(sort: \RecordingSession.startedAt, order: .reverse) private var sessions: [RecordingSession]
    @State private var pendingDelete: RecordingSession?
    @State private var path: [UUID] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                RecorderPanel().listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
                Section("Sessions") {
                    if sessions.isEmpty { Note("Start a recording and it will be listed here.") }
                    ForEach(sessions) { s in
                        NavigationLink(value: s.id) { row(s) }
                            .swipeActions { Button("Delete") { pendingDelete = s }.tint(Theme.critical) }
                    }
                }
                .listRowBackground(Theme.panel)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Observations")
            .onAppear { if DebugLaunch.value("page") == "latest", let s = sessions.first { path = [s.id] } }
            .navigationDestination(for: UUID.self) { id in
                if let s = sessions.first(where: { $0.id == id }) { SessionDetailView(session: s) }
            }
            .confirmationDialog("Delete this session?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                                titleVisibility: .visible, presenting: pendingDelete) { s in
                Button("Delete session", role: .destructive) { logger.delete(s) }
            } message: { Text("“\($0.name)” and all its observations will be removed from this iPhone. This cannot be undone.") }
        }
    }

    private func row(_ s: RecordingSession) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(s.name).font(.subheadline.weight(.medium))
            HStack(spacing: 6) {
                if s.id == logger.session?.id { StatusDot(color: Theme.critical); Text("In progress") }
                else if let end = s.endedAt { Text(Fmt.duration(end.timeIntervalSince(s.startedAt))) }
                if s.wasInterrupted { Text("Interrupted").foregroundStyle(Theme.caution) }
            }
            .font(.caption).foregroundStyle(Theme.secondary)
        }
        .padding(.vertical, 2)
    }
}

struct SessionDetailView: View {
    private enum Filter: String, CaseIterable { case all = "All", changes = "Network changes", marks = "Marks" }

    let session: RecordingSession
    @Environment(ObservationLogger.self) private var logger
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var records: [ObservationRecord] = []
    @State private var loaded = false
    @State private var filter = Filter.all
    @State private var export: ExportedFile?
    @State private var exportError: String?
    @State private var confirmsDelete = false
    @State private var renames = false
    @State private var newName = ""

    private var isLive: Bool { session.id == logger.session?.id }

    private var shown: [ObservationRecord] {
        switch filter {
        case .all: records.reversed()
        case .changes: records.reversed().filter { $0.trigger == .networkChange }
        case .marks: records.reversed().filter { $0.trigger == .manual || $0.trigger == .fieldTest || $0.trigger == .shortcut }
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if !loaded { ProgressView().frame(maxWidth: .infinity).padding(40) }
                else {
                    summary
                    if records.count > 1 { SessionCharts(records: records, maxGap: session.heartbeat * 3) }
                    Picker("Show", selection: $filter) { ForEach(Filter.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented)
                    if shown.isEmpty { Note("Nothing to show for this filter.") }
                    ForEach(shown) { r in
                        NavigationLink { ObservationDetailView(record: r) } label: { ObservationRow(record: r) }.buttonStyle(.plain)
                        Hairline()
                    }
                }
            }
            .padding(16)
        }
        .background(Theme.background)
        .navigationTitle(session.name).navigationBarTitleDisplayMode(.inline)
        .task(id: isLive ? logger.count : 0) {
            let r = await Store.records(for: session.id, in: context.container)
            if !Task.isCancelled { records = r; loaded = true }
        }
        .toolbar {
            Menu {
                Button("Export CSV", systemImage: "tablecells") { share(.csv) }
                Button("Export JSON", systemImage: "curlybraces") { share(.json) }
                Divider()
                Button("Rename", systemImage: "pencil") { newName = session.name; renames = true }
                Button("Delete session", systemImage: "trash", role: .destructive) { confirmsDelete = true }
            } label: { Label("Session actions", systemImage: "ellipsis.circle") }
        }
        .sheet(item: $export) { ShareSheet(url: $0.url) }
        .alert("Export failed", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {} message: { Text(exportError ?? "") }
        .alert("Rename session", isPresented: $renames) {
            TextField("Name", text: $newName)
            Button("Rename") { if !newName.trimmingCharacters(in: .whitespaces).isEmpty { session.name = newName; try? context.save() } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this session and all its observations?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete session", role: .destructive) { dismiss(); logger.delete(session) }
        }
    }

    private var summary: some View {
        let distance = Trail(records, markerLimit: 0).segments.reduce(0.0) { sum, s in sum + zip(s, s.dropFirst()).reduce(0.0) { $0 + $1.0.distance(to: $1.1) } }
        return Panel {
            FieldRow("Started", .value(session.startedAt.formatted(date: .abbreviated, time: .standard)))
            Hairline()
            FieldRow("Ended", FieldValue(session.endedAt?.formatted(date: .abbreviated, time: .standard), else: "In progress"),
                     detail: session.wasInterrupted ? "CellScope was closed before this session was stopped, so it ends at its last observation." : nil)
            Hairline()
            FieldRow("Observations", .value(records.count.formatted()))
            Hairline()
            FieldRow("Network changes", .value(records.filter { $0.trigger == .networkChange }.count.formatted()))
            Hairline()
            FieldRow("Trail length", .value(Fmt.metres(distance), .derived))
        }
    }

    private func share(_ format: ExportFormat) {
        let header = session.exportHeader, id = session.id, container = context.container
        Task {
            let fresh = await Store.records(for: id, in: container)
            do {
                let url = try await Task.detached {
                    let data = try ExportService.data(for: SessionExport(exportedAt: .now, session: header, observations: fresh), format: format)
                    let url = URL.temporaryDirectory.appending(path: ExportService.fileName(for: header, format: format))
                    try data.write(to: url, options: [.atomic, .completeFileProtection])
                    return url
                }.value
                export = ExportedFile(url: url)
            } catch { exportError = error.localizedDescription }
        }
    }
}

private struct ObservationRow: View {
    let record: ObservationRecord
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            TechnologyTag(technology: record.technology).frame(width: 40, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.changeSummary ?? record.note ?? record.trigger.title).font(.subheadline)
                if let p = record.point {
                    Text("\(CoordinateFormat.string(p, accuracy: record.horizontalAccuracy))  ± \(Fmt.metres(record.horizontalAccuracy ?? 0))").font(.caption).monospacedDigit().foregroundStyle(Theme.secondary)
                } else { Text("No position").font(.caption).foregroundStyle(Theme.secondary) }
            }
            Spacer()
            Text(Fmt.time(record.timestamp)).font(.caption).monospacedDigit().foregroundStyle(Theme.secondary)
        }
        .contentShape(Rectangle())
    }
}

private struct SessionCharts: View {
    let records: [ObservationRecord]
    let maxGap: TimeInterval
    @State private var selected: Date?

    var body: some View {
        let intervals = TechnologyInterval.build(from: records, maxGap: maxGap)
        let name: (String?) -> String = { $0.map { RadioTechnology(rawValue: $0).name } ?? "None reported" }
        let lanes = Set(intervals.map { name($0.technology) }).count
        Panel(title: "Radio technology") {
            Chart(intervals) { i in
                BarMark(xStart: .value("From", i.start), xEnd: .value("To", max(i.end, i.start.addingTimeInterval(1))),
                        y: .value("Technology", name(i.technology)), height: .fixed(12))
                    .foregroundStyle(Theme.color(i.technology.map { RadioTechnology(rawValue: $0).generation }))
                    .cornerRadius(2)
            }
            .chartXAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(Theme.hairline); AxisValueLabel(format: .dateTime.hour().minute()) } }
            .frame(height: CGFloat(lanes) * 32 + 28)
            Note("Gaps are times with no observations.").padding(.top, 6)
        }
        let fixes = records.filter { $0.horizontalAccuracy != nil }
        if fixes.count > 1 {
            let nearest = selected.flatMap { d in fixes.min { abs($0.timestamp.timeIntervalSince(d)) < abs($1.timestamp.timeIntervalSince(d)) } }
            Panel(title: "GPS accuracy, metres") {
                Chart {
                    ForEach(fixes) { r in
                        LineMark(x: .value("Time", r.timestamp), y: .value("Accuracy", r.horizontalAccuracy ?? 0))
                            .lineStyle(StrokeStyle(lineWidth: 2)).foregroundStyle(Theme.series)
                    }
                    if let n = nearest {
                        RuleMark(x: .value("Time", n.timestamp)).foregroundStyle(Theme.secondary)
                            .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                                Text("± \(Fmt.metres(n.horizontalAccuracy ?? 0)) at \(Fmt.time(n.timestamp))").font(.caption).monospacedDigit()
                                    .padding(6).background(Theme.background, in: RoundedRectangle(cornerRadius: 4))
                            }
                    }
                }
                .chartXSelection(value: $selected)
                .chartXAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(Theme.hairline); AxisValueLabel(format: .dateTime.hour().minute()) } }
                .chartYAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(Theme.hairline); AxisValueLabel() } }
                .frame(height: 150)
                Note("Radius of likely error; lower is better. Touch the chart to read a value.").padding(.top, 6)
            }
        }
    }
}

struct ObservationDetailView: View {
    let record: ObservationRecord
    @Environment(\.modelContext) private var context
    @State private var matches: [ReferenceTower] = []

    var body: some View {
        Screen(title: record.trigger.title) {
            Panel(title: "Observation") {
                FieldRow("Time", .value(record.timestamp.formatted(date: .abbreviated, time: .standard)))
                if let c = record.changeSummary { Hairline(); FieldRow("Change", .value(c)) }
                if let n = record.note { Hairline(); FieldRow("Note", .value(n, .userEntered)) }
                Hairline()
                FieldRow("ID", .value(record.id.uuidString))
            }
            Panel(title: "Network") {
                FieldRow("Radio technology", FieldValue(record.technology?.name))
                Hairline()
                FieldRow("Service state", .value(record.serviceState.title, .derived))
                Hairline()
                FieldRow("Service entries", .value(String(record.services.count)))
                Hairline()
                FieldRow("Data service", FieldValue(record.dataServiceID))
                Hairline()
                FieldRow("Default route", FieldValue(record.pathInterface))
                Hairline()
                FieldRow("Link quality", FieldValue(record.cellularLinkQuality))
                Hairline()
                FieldRow("Carrier", record.carrierName.map { FieldValue.value($0, record.carrierSource ?? .userEntered) } ?? .restricted)
            }
            Panel(title: "Position of this phone") {
                if let p = record.point {
                    FieldRow("Coordinates", .value(CoordinateFormat.string(p, accuracy: record.horizontalAccuracy), record.locationIsSimulated ? .simulated : .measured))
                    Hairline()
                    FieldRow("Accuracy", FieldValue(record.horizontalAccuracy.map { "± \(Fmt.metres($0))" }))
                    Hairline()
                    FieldRow("Altitude", FieldValue(record.altitude.map { Fmt.metres($0) }))
                    Hairline()
                    FieldRow("Speed", FieldValue(record.speed.map(Fmt.speed)))
                    Hairline()
                    FieldRow("Course", FieldValue(record.course.map(Fmt.degrees)))
                    if let t = record.locationTimestamp {
                        Hairline()
                        FieldRow("Fix age", .value(Fmt.duration(record.timestamp.timeIntervalSince(t))))
                    }
                } else { Note("No position was available when this was recorded.") }
            }
            if let s = record.shortcut {
                Panel(title: "From your shortcut") {
                    let rows: [(String, String?)] = [
                        ("Signal bars", s.bars.map(String.init)), ("Radio technology", s.radioTechnology), ("Carrier", s.carrierName),
                        ("Country code", s.countryCode), ("Roaming", s.isRoaming.map { $0 ? "Yes" : "No" }),
                    ]
                    ForEach(rows.filter { $0.1 != nil }, id: \.0) { FieldRow($0.0, FieldValue($0.1, .external)) }
                }
            }
            if let f = record.fieldTest { fieldTest(f) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: findMatches)
    }

    private func fieldTest(_ f: FieldTestReading) -> some View {
        Panel(title: "Field Test values") {
            let rows: [(String, String?)] = [
                ("Cell ID", f.cellID.map { String($0) }), ("TAC", f.areaCode.map { String($0) }), ("PCI", f.pci.map { String($0) }), ("ARFCN", f.arfcn.map { String($0) }),
                ("RSRP", f.rsrp.map { "\($0.formatted()) dBm" }), ("RSRQ", f.rsrq.map { "\($0.formatted()) dB" }), ("SINR", f.sinr.map { "\($0.formatted()) dB" }), ("Band", f.band),
            ]
            ForEach(rows.filter { $0.1 != nil }, id: \.0) { FieldRow($0.0, FieldValue($0.1, .userEntered)) }
            if let id = f.cellID, let s = FieldTestReading.splitLTE(cellID: id) {
                FieldRow("If LTE", .value("eNodeB \(String(s.eNodeB)), sector \(s.sector)", .derived))
            }
            if !matches.isEmpty {
                Hairline().padding(.vertical, 6)
                Text("Matches in your imported towers").font(.subheadline.weight(.medium))
                ForEach(matches) { t in Note("\(t.title): \(t.summary). From \(t.source).").padding(.top, 4) }
                Note("Same cell ID and area code as you entered. Check that the network code is yours too: these numbers repeat between carriers.").padding(.top, 6)
            }
        }
    }

    /// A link between the phone and a listed tower is claimed only when identifiers the user read
    /// from Field Test match the dataset. Proximity alone is never treated as evidence.
    private func findMatches() {
        guard let cell = record.fieldTest?.cellID, let area = record.fieldTest?.areaCode else { return }
        var d = FetchDescriptor<ReferenceTower>(predicate: #Predicate<ReferenceTower> { $0.cellID == cell && $0.areaCode == area })
        d.fetchLimit = 5
        matches = (try? context.fetch(d)) ?? []
    }
}
