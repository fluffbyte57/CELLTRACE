import MapKit
import SwiftUI
import UserNotifications

/// Reports from a second phone the user owns, and how to set it up.
struct TestPhoneView: View {
    @Environment(AppModel.self) private var model
    @State private var identity: TowerIdentity?
    @State private var reading = FieldTestReading()
    @State private var working = false
    @State private var notifications: UNAuthorizationStatus?
    @State private var copied = false
    @State private var confirmsNewCode = false
    @State private var failure: String?

    private var phone: TestPhone { model.testPhone }

    var body: some View {
        @Bindable var phone = model.testPhone
        Form {
            if let r = phone.reports.first { latest(r); screenshot(r) } else {
                Section { Note("No reports yet. Set up both phones below. The test phone does not need CellScope.") }
            }
            Section {
                NetworkField(text: $phone.networkText)
            } header: { Text("Test phone's network") } footer: { Text("Optional. Leaves out listed towers that belong to other networks.") }
            testPhoneSetup
            thisPhoneSetup
            if !phone.reports.isEmpty { history }
        }
        .scrollContentBackground(.hidden).background(Theme.background)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Test phone").navigationBarTitleDisplayMode(.inline)
        .task(id: "\(phone.reports.first?.id.uuidString ?? "")\(phone.networkText)") {
            #if DEBUG
            if DebugLaunch.value("example") != nil, phone.reports.isEmpty { phone.showExample() }
            #endif
            identity = nil
            if let r = phone.reports.first {
                let found = await phone.identity(of: r)
                if !Task.isCancelled { identity = found }
            }
        }
        .task { notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus }
        .onChange(of: phone.reports.first?.id) { reading = .init() }
        .confirmationDialog("Make a new pairing code?", isPresented: $confirmsNewCode, titleVisibility: .visible) {
            Button("New code", role: .destructive) { phone.renewCode(); copied = false }
        } message: { Text("Reports with the old code will be ignored until you update both shortcuts.") }
    }

    @ViewBuilder private func latest(_ r: TestPhoneReport) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                if let identity {
                    Text(identity.nearby.first?.name ?? "No listed tower nearby").font(.title3.weight(.semibold))
                    Text(TestPhone.sentence(r, identity.nearby)).font(.subheadline)
                    Text("Inferred").font(.caption).foregroundStyle(Theme.caution)
                } else { ProgressView() }
            }
            .accessibilityElement(children: .combine)
            Map(initialPosition: .automatic, interactionModes: [.pan, .zoom]) {
                Marker("Test phone", systemImage: "iphone", coordinate: r.position.coordinate).tint(Theme.accent)
                ForEach(identity?.nearby.prefix(3) ?? []) { Marker($0.name, systemImage: "antenna.radiowaves.left.and.right", coordinate: $0.position.coordinate).tint(Theme.caution) }
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted)).id(identity?.nearby.first?.id)
            .frame(height: 240).listRowInsets(EdgeInsets())
            .accessibilityLabel("Map of the test phone and the nearest listed towers")
            ForEach([("Carrier", r.carrier), ("Radio technology", r.radio), ("Signal bars", r.bars.map(String.init))].filter { $0.1 != nil }, id: \.0) { row in
                LabeledContent(row.0, value: row.1 ?? "")
            }
        } header: { Text("Latest report") } footer: {
            Text("Received \(r.received.formatted(date: .abbreviated, time: .shortened)). Texts can arrive late, so the phone may have moved since.")
        }
    }

    @ViewBuilder private func screenshot(_ r: TestPhoneReport) -> some View {
        Section {
            FieldTestEntry(reading: $reading, filter: .images)
            Button { Task { await identify(r) } } label: { HStack { Label("Identify its tower", systemImage: "scope"); if working { Spacer(); ProgressView() } } }
                .disabled(working || reading.cellID == nil || !reading.problems.isEmpty)
            if let found = identity, found.site != nil { TowerIdentityResult(identity: found, phone: r.position) }
        } header: { Text("The tower it is really using") } footer: {
            Text("iOS does not let Shortcuts read the cell ID. Open Field Test on the test phone with *3001#12345#, take a screenshot where the report was sent, and send it to this phone.")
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
                Button { Task {
                    do { _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) } catch { failure = error.localizedDescription }
                    notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                } } label: { Label("Allow notifications", systemImage: "bell") }
            case .denied: Note("Notifications are off. Turn them on in Settings > Apps > CellScope.")
            default: EmptyView()
            }
            if let failure { Text(failure).font(.footnote).foregroundStyle(Theme.critical) }
            steps(["In Shortcuts > Automation, add Message. Set Sender to the test phone and Message Contains to \(phone.code). Choose Run Immediately.",
                   "Add CellScope's Log Test Phone Report and set Message to Shortcut Input."])
        } header: { Text("2. On this phone") } footer: { Text("Experimental. Not yet tested on real phones.") }
    }

    private var history: some View {
        Section {
            ForEach(phone.reports.dropFirst()) { r in
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.received.formatted(date: .abbreviated, time: .shortened)).font(.subheadline)
                    Note([CoordinateFormat.string(r.position, accuracy: nil), r.carrier, r.radio].compactMap { $0 }.joined(separator: ", "))
                }
            }
            Button("Delete all reports", role: .destructive) { do { try phone.clear() } catch { failure = error.localizedDescription } }
        } header: { Text("Earlier reports") } footer: { Text("The last \(TestPhone.kept) are kept on this iPhone.") }
    }

    private func identify(_ r: TestPhoneReport) async {
        working = true
        defer { working = false }
        let asked = reading, found = await phone.identity(of: r, reading: asked)
        if asked == reading, r.id == phone.reports.first?.id { identity = found }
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
