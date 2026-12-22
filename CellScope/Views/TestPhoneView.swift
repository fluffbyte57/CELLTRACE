import MapKit
import MessageUI
import SwiftUI
import UserNotifications

/// Reports from a second phone the user owns, and how to set it up.
struct TestPhoneView: View {
    private enum Extra: String, Identifiable { case details, logs; var id: String { rawValue } }
    private enum Kind: String, CaseIterable { case android = "Android", iphone = "iPhone" }

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scene
    @AppStorage("testPhoneKind") private var kind = Kind.android
    @State private var reading = FieldTestReading()
    @State private var fromScreenshot: (identity: TowerIdentity, estimate: CellLocator.Estimate?)?
    @State private var working = false
    @State private var notifications: UNAuthorizationStatus?
    @State private var copied = false
    @State private var confirmsNewCode = false
    @State private var composes: String?
    @State private var opens: Extra?
    @State private var failure: String?

    private var phone: TestPhone { model.testPhone }

    var body: some View {
        @Bindable var phone = model.testPhone
        Form {
            Picker("Test phone", selection: $kind) { ForEach(Kind.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented)
            if kind == .android { link; powerOn }
            if let r = phone.reports.first {
                latest(r)
                if r.bootCount == nil, r.cell.cellID == nil { screenshot(r) } else { details(r) }
            } else {
                Section { Note("No reports yet. Set up both phones below.") }
            }
            if kind == .android { androidSetup } else {
                Section { NetworkField(text: $phone.networkText) } header: { Text("Test phone's network") } footer: { Text("Optional. Leaves out listed towers that belong to other networks.") }
                testPhoneSetup
            }
            if hasSIM || kind == .iphone { thisPhoneSetup }
            if !phone.reports.isEmpty { history }
        }
        .scrollContentBackground(.hidden).background(Theme.background)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Test phone").navigationBarTitleDisplayMode(.inline)
        .task(id: phone.networkText) {
            #if DEBUG
            if DebugLaunch.value("example") != nil, phone.reports.isEmpty { await phone.showExample() }
            #endif
            await phone.refresh()
        }
        .task { notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus }
        .onAppear { connect() }
        .onChange(of: "\(kind.rawValue)\(phone.code)\(scene == .background)") { connect() }
        // Sheets, because opening another page would end the Wi-Fi link.
        .sheet(item: $opens) { page in
            NavigationStack {
                Group { if page == .details { AndroidDetailsView(link: phone.android) } else { AndroidLogsView(link: phone.android) } }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { opens = nil } } }
            }
        }
        .onDisappear { phone.android.stop() }
        .onChange(of: phone.reports.first?.id) { (reading, fromScreenshot) = (.init(), nil) }
        .onChange(of: reading) { fromScreenshot = nil }
        .sheet(isPresented: Binding(get: { composes != nil }, set: { if !$0 { composes = nil } })) { MessageSheet(text: composes ?? "").ignoresSafeArea() }
        .confirmationDialog("Make a new pairing code?", isPresented: $confirmsNewCode, titleVisibility: .visible) {
            Button("New code", role: .destructive) { phone.renewCode(); copied = false }
        } message: { Text("Reports with the old code will be ignored until you update both phones.") }
    }

    private func connect() {
        if kind == .android, scene != .background { phone.startLink() } else { phone.android.stop() }
    }

    private func askToNotify() async {
        do { _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) } catch { failure = error.localizedDescription }
        notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private var hasSIM: Bool { phone.reports.first?.hasSIM != false }

    private var powerOn: some View {
        Section {
            Toggle("Tell me when it turns on", isOn: Binding(get: { phone.tellsWhenOn }, set: { on in
                phone.tellsWhenOn = on
                if on { Task { await askToNotify() } }
            }))
            if phone.tellsWhenOn, notifications == .denied { Note("Notifications are off. Turn them on in Settings > Apps > CellScope.") }
        } footer: {
            Text("Works by Bluetooth, so the phone must be nearby, usually in the same home. CellScope can be closed, but do not force-quit it, and open it once after restarting this iPhone.")
        }
    }

    private var link: some View {
        Section {
            HStack {
                switch phone.android.status {
                case .connected: Label("Connected over Wi-Fi", systemImage: "wifi").foregroundStyle(Theme.good)
                case .blocked: Label("Local Network access is off", systemImage: "wifi.slash").foregroundStyle(Theme.caution)
                case .unreachable: Label("Found it, but no answer. Check the code there.", systemImage: "exclamationmark.triangle").foregroundStyle(Theme.caution)
                default: Label("Looking on this Wi-Fi", systemImage: "wifi"); Spacer(); ProgressView()
                }
            }
            if phone.android.status == .connected {
                Button { Task { await phone.android.send("ring") } } label: { Label("Ring it", systemImage: "speaker.wave.3") }
                Button { Task { await phone.android.send("quiet") } } label: { Label("Stop ringing", systemImage: "speaker.slash") }
                Button { opens = .details } label: { Label("Everything about it", systemImage: "info.circle") }
                Button { opens = .logs } label: { Label("Its logs", systemImage: "doc.text.magnifyingglass") }
            }
            if hasSIM, MFMessageComposeViewController.canSendText() {
                Button { composes = "CellScope \(phone.code) locate" } label: { Label("Text it for its location", systemImage: "message") }
                Button { composes = "CellScope \(phone.code) ring" } label: { Label("Text it to ring", systemImage: "bell") }
            }
            NavigationLink { BluetoothView() } label: { Label("Point me to it by Bluetooth", systemImage: "location.north.line") }
        } header: { Text("Find it") } footer: {
            Text(phone.android.status == .blocked ? "Allow Local Network in Settings > Apps > CellScope." : "Wi-Fi works while this screen is open and both phones are on the same network.\(hasSIM ? " Texts work anywhere with cellular signal." : "")")
        }
    }

    @ViewBuilder private func latest(_ r: TestPhoneReport) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(TestPhone.sentence(r, phone.identity)).font(.subheadline.weight(.medium))
                if let m = phone.identity?.match { Text(m.evidence.title).font(.caption).foregroundStyle(m.evidence >= .sameSite ? Theme.good : Theme.caution) }
                if let e = r.estimate {
                    Note("From towers alone: within about \(Fmt.rough(e.radius)), using \(e.towers) \(e.towers == 1 ? "tower" : "towers").")
                    if let p = r.position { Note("GPS puts it \(Fmt.rough(max(1, e.center.distance(to: p)))) from the middle of that.") }
                }
                if let p = r.position {
                    Note("GPS \(CoordinateFormat.string(p, accuracy: r.accuracy))")
                    if let a = r.accuracy { Note("Accurate to about \(Fmt.metres(a))") }
                    if let old = r.fixAge, old > 60 { Note("That fix was \(Fmt.duration(old)) old when sent.") }
                }
            }
            .accessibilityElement(children: .combine)
            if r.place != nil { map(r, phone.identity, r.estimate) }
        } header: { Text("Latest report") } footer: {
            Text("By \(r.route.rawValue), \((r.sent ?? r.received).formatted(date: .abbreviated, time: .standard)). The phone may have moved since. Tower estimates are rough.")
        }
    }

    private func map(_ r: TestPhoneReport, _ identity: TowerIdentity?, _ estimate: CellLocator.Estimate?) -> some View {
        Map(initialPosition: .automatic, interactionModes: [.pan, .zoom]) {
            if let p = r.position {
                MapCircle(center: p.coordinate, radius: max(5, r.accuracy ?? 5)).foregroundStyle(Theme.accent.opacity(0.15)).stroke(Theme.accent, lineWidth: 1)
                Marker("GPS", systemImage: "iphone", coordinate: p.coordinate).tint(Theme.accent)
            }
            if let e = estimate { MapCircle(center: e.center.coordinate, radius: e.radius).foregroundStyle(Theme.caution.opacity(0.12)).stroke(Theme.caution.opacity(0.7), lineWidth: 1) }
            if let m = identity?.match { Marker(m.name ?? "In use", systemImage: "antenna.radiowaves.left.and.right", coordinate: m.position.coordinate).tint(Theme.good) }
            else { ForEach(identity?.nearby.prefix(3) ?? []) { Marker($0.name, systemImage: "antenna.radiowaves.left.and.right", coordinate: $0.position.coordinate).tint(Theme.caution) } }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted)).id("\(r.id)\(identity == nil)\(estimate == nil)")
        .frame(height: 260).listRowInsets(EdgeInsets())
        .accessibilityLabel("Map of the test phone and the towers above")
    }

    private func details(_ r: TestPhoneReport) -> some View {
        Section {
            let rows = Self.rows(r)
            ForEach(rows, id: \.0) { row in LabeledContent(row.0, value: row.1).textSelection(.enabled) }
        } header: { Text("Measured by the test phone") }
    }

    private static func rows(_ r: TestPhoneReport) -> [(String, String)] {
        var rows: [(String, String)] = []
        func add(_ name: String, _ value: String?) { if let value { rows.append((name, value)) } }
        let c = r.cell
        add("Phone", r.model)
        add("Battery", r.battery)
        if let b = r.booted { add("Turned on", b.formatted(date: .abbreviated, time: .shortened)) }
        if r.hasSIM == false { add("SIM", "None") }
        if r.onlyHears == true { add("Service", "None, only hears this cell") }
        add("Wi-Fi", r.wifi)
        add("Carrier", r.carrier)
        add("Radio", r.radio)
        if let n = r.network { add("Network", "\(n.mcc)-\(n.mnc)") }
        if let id = c.cellID {
            add("Cell ID", String(id))
            if r.radio?.hasPrefix("LTE") == true, let s = FieldTestReading.splitLTE(cellID: id) { add("eNodeB, sector", "\(String(s.eNodeB)), \(s.sector)") }
        }
        if let v = c.areaCode { add("TAC", String(v)) }
        if let v = c.pci { add("PCI", String(v)) }
        add("Band", c.band)
        if let v = c.rsrp { add("RSRP", "\(v.formatted()) dBm") }
        if let v = c.rsrq { add("RSRQ", "\(v.formatted()) dB") }
        if let v = c.sinr { add("SINR", "\(v.formatted()) dB") }
        if let t = r.timingAdvance {
            let metres: Double = (Double(t) + 0.5) * TimingAdvance.step(numerology: 0)
            add("Timing advance", "\(t), about \(Fmt.rough(metres))")
        }
        if !r.neighbours.isEmpty { add("Neighbour cells", r.neighbours.map { "PCI \($0.pci) at \(Int($0.rsrp))" }.joined(separator: ", ")) }
        return rows
    }

    @ViewBuilder private func screenshot(_ r: TestPhoneReport) -> some View {
        Section {
            FieldTestEntry(reading: $reading, filter: .images)
            Button { Task { await identify(r) } } label: { HStack { Label("Identify its tower", systemImage: "scope"); if working { Spacer(); ProgressView() } } }
                .disabled(working || reading.cellID == nil || !reading.problems.isEmpty)
            if let f = fromScreenshot {
                TowerIdentityResult(identity: f.identity, phone: r.position)
                if let e = f.estimate { Note("From that tower alone, the phone is within about \(Fmt.rough(e.radius)) of it.") }
            }
        } header: { Text("The tower it is really using") } footer: {
            Text("iOS does not let Shortcuts read the cell ID. Open Field Test on the test phone with *3001#12345#, take a screenshot where the report was sent, and send it to this phone.")
        }
    }

    private var androidSetup: some View {
        Section {
            LabeledContent("Pairing code") { Text(phone.code).font(.body.monospaced()).textSelection(.enabled) }
            steps(["Install CellScope Link on the Android phone over USB. The README has the steps.",
                   "Enter the pairing code there. If it has a working SIM, you can also enter this iPhone's number for texts.",
                   "Tap Start sharing and allow what it asks for.",
                   "Tap both Keep sharing buttons, so it still answers with the screen off and after a restart.",
                   "For full system logs, switch on Use root there and allow it in your root manager.",
                   "For requests by text, turn off RCS chats in Google Messages. CellScope Link only sees ordinary SMS."])
            Button("New pairing code") { confirmsNewCode = true }
        } header: { Text("1. On the Android phone") } footer: {
            Text("Only set this up on a phone you own. A notification stays visible on it while it shares. Root is used only if you switch it on there.")
        }
    }

    private var testPhoneSetup: some View {
        Section {
            LabeledContent("Pairing code") { Text(phone.code).font(.body.monospaced()).textSelection(.enabled) }
            Button { UIPasteboard.general.string = TestPhoneReport.template(code: phone.code); copied = true } label: { Label(copied ? "Copied" : "Copy message text", systemImage: copied ? "checkmark" : "doc.on.doc") }
            steps(["Send the copied text to the test phone.",
                   "There, open Shortcuts > Automation and add Airplane Mode, Is Turned Off, Run Immediately.",
                   "Add Wait, 20 seconds, so it can find a network. Then add Get Current Location.",
                   "Add Get Network Details three times, set to Cellular: Carrier Name, Radio Technology and Number of Signal Bars.",
                   "Add Text and paste the copied text. Replace each word in brackets with the matching variable. For latitude and longitude, insert Current Location, then tap it and choose the detail.",
                   "Add Send Message with that text, to this phone's number. Turn off Show When Run.",
                   "Add Show Notification saying the position was sent, so the phone always shows when it reports.",
                   "Run it once by hand and allow everything it asks for."])
            Button("New pairing code") { confirmsNewCode = true }
        } header: { Text("1. On the test phone") } footer: {
            Text("Only set this up on a phone you own. Shortcuts has no trigger for cellular connecting, so it runs when you turn Airplane Mode off. Keep the phone unlocked: some people report that Shortcuts cannot send texts from a locked phone. Your carrier or Apple delivers the text, so the position leaves the phone that way.")
        }
    }

    private var thisPhoneSetup: some View {
        Section {
            switch notifications {
            case .notDetermined:
                Button { Task { await askToNotify() } } label: { Label("Allow notifications", systemImage: "bell") }
            case .denied: Note("Notifications are off. Turn them on in Settings > Apps > CellScope.")
            default: EmptyView()
            }
            if let failure { Text(failure).font(.footnote).foregroundStyle(Theme.critical) }
            steps(["This part is for texts, so you are notified when CellScope is closed. In Shortcuts > Automation, add Message. Set Sender to the test phone and Message Contains to \(phone.code). Choose Run Immediately.",
                   "Add CellScope's Log Test Phone Report and set Message to Shortcut Input."])
        } header: { Text("2. On this phone") } footer: { Text("Experimental. Not yet tested on real phones.") }
    }

    private var history: some View {
        Section {
            ForEach(phone.reports.dropFirst()) { r in
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.received.formatted(date: .abbreviated, time: .shortened)).font(.subheadline)
                    Note([r.place.map { CoordinateFormat.string($0, accuracy: r.position == nil ? r.estimate?.radius : r.accuracy) }, r.carrier, r.radio].compactMap { $0 }.joined(separator: ", "))
                }
            }
            Button("Delete all reports", role: .destructive) { do { try phone.clear() } catch { failure = error.localizedDescription } }
        } header: { Text("Earlier reports") } footer: { Text("The last \(TestPhone.kept) are kept on this iPhone.") }
    }

    private func identify(_ r: TestPhoneReport) async {
        working = true
        defer { working = false }
        let asked = reading, found = await phone.locate(r, reading: asked)
        if asked == reading, r.id == phone.reports.first?.id { fromScreenshot = found }
    }

    private func steps(_ s: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(s.enumerated()), id: \.offset) { i, t in
                HStack(alignment: .firstTextBaseline, spacing: 8) { Text("\(i + 1).").monospacedDigit().foregroundStyle(Theme.secondary); Text(t) }
            }
        }
        .font(.subheadline)
    }
}

/// The user picks the recipient and presses Send. CellScope never stores the number.
private struct MessageSheet: UIViewControllerRepresentable {
    let text: String
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let c = MFMessageComposeViewController()
        c.body = text
        c.messageComposeDelegate = context.coordinator
        return c
    }
    func updateUIViewController(_ c: MFMessageComposeViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator { dismiss() } }

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let done: () -> Void
        init(done: @escaping () -> Void) { self.done = done }
        nonisolated func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
            MainActor.assumeIsolated { done() }
        }
    }
}
