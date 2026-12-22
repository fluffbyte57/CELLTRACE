import PhotosUI
import SwiftUI

struct OverviewView: View {
    @Environment(CellularMonitor.self) private var cellular
    @Environment(LocationMonitor.self) private var location
    @Environment(ObservationLogger.self) private var logger
    @AppStorage(Preferences.carrierLabelKey) private var carrierLabel = ""

    var body: some View {
        NavigationStack {
            Screen(title: "Overview") {
                radio
                position
                RecorderPanel()
                Panel(title: "Latest network change") {
                    if let e = cellular.events.first {
                        Text(e.summary).font(.subheadline)
                        Text(Fmt.time(e.date)).font(.caption).monospacedDigit().foregroundStyle(Theme.secondary).padding(.top, 2)
                    } else {
                        Note("None since CellScope opened. Changes appear here as soon as iOS reports them.")
                    }
                }
            }
        }
    }

    private var radio: some View {
        let tech = cellular.snapshot.activeTechnology.map(RadioTechnology.init(rawValue:))
        return Panel {
            HStack(alignment: .firstTextBaseline) {
                Text(tech?.name ?? (cellular.snapshot.services.isEmpty ? "No radio reported" : "No single active radio"))
                    .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                    .minimumScaleFactor(0.6).lineLimit(1)
                Spacer()
                TechnologyTag(technology: tech)
            }
            Text(tech?.detail ?? cellular.snapshot.serviceState.explanation).font(.footnote).foregroundStyle(Theme.secondary).padding(.bottom, 8)
            Hairline()
            FieldRow("Carrier", cellular.carrierField(label: carrierLabel))
            Hairline()
            FieldRow("Service state", .value(cellular.snapshot.serviceState.title, .derived))
            Hairline()
            FieldRow("Link quality", cellular.linkQualityField)
        }
    }

    private var position: some View {
        Panel(title: "Position") {
            if location.isAuthorized {
                if let f = location.fix {
                    Text(CoordinateFormat.string(f.point, accuracy: f.horizontalAccuracy))
                        .font(.title3.weight(.medium)).monospacedDigit().minimumScaleFactor(0.7).lineLimit(1).textSelection(.enabled)
                        .padding(.bottom, 4)
                    if f.isSimulated { Label("Simulated by software, not a real fix", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.caution) }
                    FieldRow("Accuracy", .value("± \(Fmt.metres(f.horizontalAccuracy))"))
                    Hairline()
                    FieldRow("Altitude", FieldValue(f.altitude.map { a in "\(Fmt.metres(a)) ± \(Fmt.metres(f.verticalAccuracy ?? 0))" }))
                    Hairline()
                    FieldRow("Speed", FieldValue(f.speed.map(Fmt.speed)))
                    Hairline()
                    FieldRow("Course", FieldValue(f.course.map(Fmt.degrees), else: "Not moving"))
                    Hairline()
                    FieldRow("Compass heading", FieldValue(location.heading.map(Fmt.degrees)))
                    Hairline()
                    FieldRow("Fix time", .value(Fmt.time(f.timestamp)))
                } else {
                    HStack(spacing: 10) { ProgressView(); Text("Waiting for a fix").foregroundStyle(Theme.secondary) }
                }
                Hairline()
            }
            FieldRow("GPS access", .value(location.statusTitle))
            LocationAccessPrompt()
            if let e = location.lastError { Text(e).font(.caption).foregroundStyle(Theme.critical) }
        }
    }
}

/// Explains why location is needed before the system prompt appears, and what to do if it was refused.
struct LocationAccessPrompt: View {
    @Environment(LocationMonitor.self) private var location
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch location.authorization {
            case .notDetermined:
                Note("CellScope pairs each network reading with where you were standing, and draws your trail. Positions are stored only on this iPhone. GPS runs while a screen shows it or you are recording.")
                Button("Allow location") { location.requestAccess() }.buttonStyle(.primary)
            case .denied, .restricted:
                Note("Location is off, so observations are recorded without coordinates. Everything else still works.")
                Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } }.buttonStyle(.bordered)
            default:
                if !location.isPrecise {
                    Note("Precise Location is off, so positions may be several kilometres out.")
                    Button("Use precise location for now") { location.requestPrecise() }.buttonStyle(.bordered)
                }
            }
        }
    }
}

struct RecorderPanel: View {
    @Environment(ObservationLogger.self) private var logger
    @Environment(LocationMonitor.self) private var location
    @State private var showsMark = false
    @State private var showsSettings = false

    var body: some View {
        Panel(title: "Recording") {
            HStack(spacing: 8) {
                StatusDot(color: logger.state == .recording ? Theme.critical : logger.state == .paused ? Theme.caution : Theme.secondary)
                switch logger.state {
                case .idle: Text("Not recording").foregroundStyle(Theme.secondary)
                case .paused: Text("Paused, \(logger.count) observations")
                case .recording: Text("Recording, \(logger.count) observations")
                }
                Spacer()
                if logger.state != .idle, let start = logger.session?.startedAt {
                    Text(start, style: .timer).monospacedDigit().foregroundStyle(Theme.secondary)
                }
            }
            .font(.subheadline)
            .padding(.bottom, 12)

            HStack(spacing: 10) {
                switch logger.state {
                case .idle:
                    Button { logger.start() } label: { Label("Start", systemImage: "record.circle") }.buttonStyle(.primary)
                case .recording:
                    Button { logger.pause() } label: { Label("Pause", systemImage: "pause.fill") }.buttonStyle(.bordered)
                case .paused:
                    Button { logger.resume() } label: { Label("Resume", systemImage: "play.fill") }.buttonStyle(.primary)
                }
                if logger.state != .idle {
                    Button { logger.stop() } label: { Label("Stop", systemImage: "stop.fill") }.buttonStyle(.bordered).tint(Theme.critical)
                    Button { showsMark = true } label: { Label("Mark", systemImage: "plus") }.buttonStyle(.bordered)
                }
                Spacer()
                Button { showsSettings = true } label: { Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44) }
                    .buttonStyle(.borderless) // keeps a List row from treating the whole row as this button
                    .accessibilityLabel("Sampling settings")
            }
            if logger.state == .recording, !location.isAuthorized {
                Note("Recording without coordinates because location access is off.").padding(.top, 10)
            }
            if let e = logger.errorMessage { Text(e).font(.caption).foregroundStyle(Theme.critical).padding(.top, 8) }
        }
        .sheet(isPresented: $showsMark) { MarkSheet() }
        .sheet(isPresented: $showsSettings) { SamplingSheet() }
    }
}

struct SamplingSheet: View {
    @Environment(ObservationLogger.self) private var logger
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var logger = logger
        NavigationStack {
            Form {
                Section {
                    Picker("After moving", selection: $logger.policy.minimumDistance) {
                        ForEach([10.0, 25, 50, 100, 250], id: \.self) { Text(Fmt.metres($0)).tag($0) }
                    }
                    Picker("Otherwise every", selection: $logger.policy.heartbeat) {
                        ForEach([30.0, 60, 120, 300], id: \.self) { Text(Fmt.duration($0)).tag($0) }
                    }
                } header: { Text("Record an observation") } footer: {
                    Text("Network changes are always recorded immediately. Movement smaller than the GPS accuracy is ignored as jitter.")
                }
                Section {
                    Toggle("Keep recording when locked", isOn: $logger.recordsInBackground)
                } footer: {
                    Text("Uses more battery and shows the blue location indicator. When off, recording is suspended while CellScope is in the background and continues when you return.")
                }
            }
            .navigationTitle("Sampling").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Adds a manual observation, optionally with values copied from Apple's Field Test screen.
struct MarkSheet: View {
    @Environment(ObservationLogger.self) private var logger
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var reading = FieldTestReading()
    @State private var photos: [PhotosPickerItem] = []
    @State private var scanMessage: String?
    @State private var scanning = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Note") { TextField("Optional", text: $note, axis: .vertical) }
                Section {
                    PhotosPicker(selection: $photos, maxSelectionCount: 6, matching: .screenshots) { Label("Read from screenshots", systemImage: "text.viewfinder") }
                        .disabled(scanning)
                    if scanning { ProgressView() }
                    if let scanMessage { Text(scanMessage).font(.footnote).foregroundStyle(Theme.secondary) }
                    field("Cell ID", $reading.cellID)
                    field("TAC", $reading.areaCode)
                    field("PCI", $reading.pci)
                    field("ARFCN", $reading.arfcn)
                    field("RSRP, dBm", $reading.rsrp)
                    field("RSRQ, dB", $reading.rsrq)
                    field("SINR, dB", $reading.sinr)
                    LabeledContent("Band") {
                        TextField("such as B66 or n77", text: Binding(get: { reading.band ?? "" }, set: { reading.band = $0.isEmpty ? nil : $0 }))
                            .autocorrectionDisabled().multilineTextAlignment(.trailing)
                    }
                    if let id = reading.cellID, let s = FieldTestReading.splitLTE(cellID: id) {
                        Text("If this is an LTE cell: eNodeB \(String(s.eNodeB)), sector \(s.sector)").font(.footnote).foregroundStyle(Theme.secondary)
                    }
                    ForEach(reading.problems, id: \.self) { Text($0).font(.footnote).foregroundStyle(Theme.critical) }
                } header: { Text("Field Test values") } footer: {
                    Text("Apps cannot read these. Dial *3001#12345# in Phone to open Apple's Field Test screen, then type what it shows or take screenshots and read them here. Check every value: text recognition makes mistakes. They are stored as user-entered, and the screenshots are not kept.")
                }
            }
            .onChange(of: photos) { _, new in if !new.isEmpty { Task { await scan(new) } } }
            .navigationTitle("Mark observation").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        logger.mark(note: note.isEmpty ? nil : note, fieldTest: reading.isEmpty ? nil : reading)
                        dismiss()
                    }
                    .disabled(!reading.problems.isEmpty || logger.state == .idle)
                }
            }
        }
    }

    private func scan(_ items: [PhotosPickerItem]) async {
        scanning = true
        defer { scanning = false; photos = [] }
        var found = FieldTestReading(), failed = 0
        for item in items {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { failed += 1; continue }
                found.fill(from: try await FieldTestScanner.read(data))
            } catch { failed += 1 }
        }
        if found.isEmpty { scanMessage = failed > 0 ? "The screenshot could not be opened." : "No known Field Test values were found. Type them in instead." }
        else {
            // A new scan replaces older values, but keeps anything it did not find.
            found.fill(from: reading)
            reading = found
            scanMessage = failed > 0 ? "Some screenshots could not be opened. Check the values below." : "Check the values below against your screenshots."
        }
    }

    private func field(_ label: String, _ value: Binding<Int?>) -> some View {
        LabeledContent(label) {
            TextField("–", value: value, format: .number.grouping(.never)).keyboardType(.numberPad).multilineTextAlignment(.trailing)
        }
    }

    private func field(_ label: String, _ value: Binding<Double?>) -> some View {
        LabeledContent(label) {
            TextField("–", value: value, format: .number.grouping(.never)).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
        }
    }
}
