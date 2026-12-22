import SwiftUI

extension Fmt {
    /// Two significant digits: more would suggest a precision these estimates do not have.
    static func rough(_ v: Double) -> String {
        let n = FloatingPointFormatStyle<Double>.number.precision(.significantDigits(1...2)).grouping(.never)
        return v >= 1000 ? "\((v / 1000).formatted(n)) km" : "\(v.formatted(n)) m"
    }
    static func range(_ r: DistanceRange, limit: Double) -> String {
        switch (r.near > 0, r.far) {
        case (true, let far?): "\(rough(r.near)) to \(rough(far))"
        case (false, let far?): "Under \(rough(far))"
        case (true, nil): "More than \(rough(r.near))"
        case (false, nil): "Anywhere up to \(rough(limit)) or more"
        }
    }
}

/// Distance to the serving cell from values the user read in Field Test.
struct SignalDistanceView: View {
    @Environment(\.modelContext) private var context
    @State private var rsrp: Double?
    @State private var band = "B66"
    @State private var site = SignalDistance.Site.tower
    @State private var place = SignalDistance.Place.outdoors
    @State private var advance: Int?
    @State private var source: String?

    var body: some View {
        Screen(title: "Distance from signal") {
            Panel(title: "From signal strength") {
                if let source { Note(source).padding(.bottom, 6) }
                row("RSRP, dBm") {
                    TextField("such as -95", value: $rsrp, format: .number.grouping(.never)).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
                }
                Hairline()
                row("Band") { Picker("Band", selection: $band) { ForEach(CellBand.all) { Text($0.id).tag($0.id) } }.labelsHidden() }
                Hairline()
                row("Antenna") { Picker("Antenna", selection: $site) { ForEach(SignalDistance.Site.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden() }
                Hairline()
                row("You are") { Picker("You are", selection: $place) { ForEach(SignalDistance.Place.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden() }
                Hairline()
                if let rsrp, let b = CellBand.named(band) {
                    if let problem = FieldTestReading(rsrp: rsrp).problems.first {
                        Text(problem).font(.footnote).foregroundStyle(Theme.critical).padding(.top, 8)
                    } else {
                        let r = SignalDistance.estimate(rsrp: rsrp, gigahertz: b.gigahertz, site: site, place: place)
                        result(Fmt.range(r, limit: SignalDistance.modelLimits.upperBound))
                    }
                } else { Note("Enter the RSRP shown in Field Test.").padding(.top, 8) }
                Note("The near end assumes buildings in the way, the far end a clear view. The tower's real power is unknown, so typical values are assumed. This gives no direction and does not say which tower it is.").padding(.top, 8)
            }
            Panel(title: "From timing advance") {
                row("Timing advance") {
                    TextField("whole number", value: $advance, format: .number.grouping(.never)).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                }
                Hairline()
                if let advance, (0...3846).contains(advance), let b = CellBand.named(band) {
                    result(Fmt.range(TimingAdvance.range(advance, numerology: b.numerology), limit: 0))
                    Note("One step is about \(Int(TimingAdvance.step(numerology: b.numerology).rounded())) m on \(band), assuming its usual channel spacing.").padding(.top, 8)
                } else if advance != nil {
                    Text("Timing advance should be 0 to 3846").font(.footnote).foregroundStyle(Theme.critical).padding(.top, 8)
                }
                Note("This is the reliable method, because it measures how long the radio signal takes. The network measures it, and iOS does not give it to apps. Use this only if your Field Test screen or a diagnostic log shows a value.").padding(.top, 8)
            }
            Panel(title: "Why not use connection speed?") {
                Text("Download speed depends mostly on how busy the cell is and how much spectrum it has. Ping does not help either: radio covers 150 km there and back in one millisecond, while network delays vary by many milliseconds.").font(.subheadline)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard rsrp == nil, let last = await Store.allRecords(in: context.container).last(where: { $0.fieldTest?.rsrp != nil }),
                  let f = last.fieldTest else { return }
            rsrp = f.rsrp
            if let b = CellBand.named(f.band) { band = b.id }
            source = "Filled in from your Field Test entry at \(last.timestamp.formatted(date: .abbreviated, time: .shortened)). Check the band and antenna."
        }
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack { Text(label).foregroundStyle(Theme.secondary); Spacer(); content() }.font(.subheadline).frame(minHeight: 44)
    }

    private func result(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(text).font(.title2.weight(.semibold)).monospacedDigit()
            Text("Estimated").font(.caption2).foregroundStyle(Theme.caution)
        }
        .padding(.top, 10).accessibilityElement(children: .combine)
    }
}

struct BluetoothView: View {
    @State private var ranger = BluetoothRanger()
    @State private var surroundings = BluetoothDistance.Surroundings.room
    @State private var namedOnly = true
    @State private var selected: UUID?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Screen(title: "Bluetooth finder") {
            Panel {
                Picker("Surroundings", selection: $surroundings) { ForEach(BluetoothDistance.Surroundings.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                Toggle("Named devices only", isOn: $namedOnly).font(.subheadline).padding(.top, 10)
                Note("Estimated from signal strength. A body or wall in the way can make a device look several times farther. Tap a device to find its direction or calibrate it.").padding(.top, 8)
            }
            let shown = ranger.devices.filter { !namedOnly || $0.name != nil }
            switch ranger.status {
            case .starting: ProgressView().padding(30)
            case .off: Note("Bluetooth is off. Turn it on in Settings.")
            case .denied: Note("CellScope is not allowed to use Bluetooth. Change this in Settings > Apps > CellScope.")
            case .unsupported: Note("Bluetooth is not available here. The simulator has no Bluetooth radio.")
            case .scanning where shown.isEmpty: Note(namedOnly ? "Listening. No named devices heard yet." : "Listening. Nothing heard yet.")
            case .scanning:
                Panel(title: "Nearby, strongest first") {
                    ForEach(shown) { d in
                        device(d)
                        if d.id != shown.last?.id { Hairline() }
                    }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { ranger.start() }
        .onDisappear { ranger.stop() }
        .onChange(of: phase) { _, new in if new == .active { ranger.start() } else if new == .background { ranger.stop() } }
    }

    @ViewBuilder private func device(_ d: BluetoothRanger.Device) -> some View {
        let model = ranger.model(for: d, surroundings)
        if let rssi = d.signal.value {
            VStack(alignment: .leading, spacing: 8) {
                Button { selected = selected == d.id ? nil : d.id } label: {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.name ?? "Unnamed \(d.id.uuidString.prefix(4))").font(.subheadline.weight(.medium)).lineLimit(1)
                            Note("\(Int(rssi)) dBm\(model.isCalibrated ? ", calibrated" : "")").monospacedDigit()
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("about \(Fmt.rough(model.distance(rssi: rssi)))").font(.subheadline.weight(.semibold)).monospacedDigit()
                            Note(Fmt.range(model.range(rssi: rssi), limit: 0)).monospacedDigit()
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if selected == d.id {
                    NavigationLink { FindDeviceView(device: d, surroundings: surroundings) } label: { Label("Find direction", systemImage: "location.north.line") }.buttonStyle(.primary)
                    Note("To improve distance, hold this iPhone one metre from the device with nothing between them, wait ten seconds, then calibrate.")
                    HStack {
                        Button("Calibrate at 1 m") { ranger.calibrate(d.id, atOneMetre: rssi) }.buttonStyle(.primary).disabled(d.signal.count < 5)
                        if model.isCalibrated { Button("Reset") { ranger.calibrate(d.id, atOneMetre: nil) }.padding(.leading, 8) }
                    }
                }
            }
            .padding(.vertical, 8)
        }
    }
}

/// How to get more than an app may read, using only features Apple gives the phone's owner.
struct MoreDataView: View {
    var body: some View {
        Screen(title: "Get more cell data") {
            Panel(title: "Live signal bars, through Shortcuts") {
                steps(["In Apple's Shortcuts app, create a shortcut and add Get Network Details. Set it to Cellular and Number of Signal Bars.",
                       "Add CellScope's Log Signal Reading action and set Signal Bars to the result of the first action.",
                       "To add carrier, radio technology, country or roaming, repeat Get Network Details for each and connect it to the matching field.",
                       "Run it from the Home Screen, the Action button or an automation. For a series, put the actions inside Repeat with a Wait."])
                Note("Readings join the current recording. Otherwise they are kept in a session called Shortcuts readings.").padding(.top, 8)
                if let url = URL(string: "shortcuts://create-shortcut") { Link("Open Shortcuts", destination: url).font(.subheadline).padding(.top, 10) }
            }
            Panel(title: "Signal strength and cell ID, from Field Test") {
                steps(["Dial *3001#12345# in Phone and open the serving cell pages.",
                       "Take a screenshot of each page.",
                       "While recording, choose Mark, then Read from screenshots. Check the values and save."])
                Note("The screenshot is read on this iPhone and is not kept by CellScope.").padding(.top, 8)
            }
            Panel(title: "Which tower, in one step") {
                steps(["In Shortcuts, create a shortcut with Take Screenshot, then Get Current Location, then CellScope's Identify Tower from Screenshot. Connect the first two results to it.",
                       "Assign it to the Action button in Settings.",
                       "Open Field Test on the page with the cell ID and press the button. If the signal strength is on another page, press it there within 90 seconds."])
                Note("Experimental. Some iOS versions may not let Take Screenshot run from the Action button. If yours does not, take screenshots yourself and use Identify my tower in Research.").padding(.top, 8)
            }
            Panel(title: "Modem logs, for experts") {
                Text("Apple offers a Baseband logging profile on its developer site. With it installed, a system diagnosis contains the modem's messages. CellGuard, a free app from TU Darmstadt, reads those files on the phone and lists the cells you used. CellScope is not connected with it.").font(.subheadline)
                Note("The profile expires after 21 days. System diagnosis files hold a lot of private data, so do not share them.").padding(.top, 8)
            }
            Panel(title: "Carrier entitlement") {
                Text("This would not help. The public kind is granted by Apple to carriers and their partners, and covers SIM sign-in tokens and eSIM setup. It includes no signal strength, cell ID or neighbours. The private kind that Apple's own apps use cannot be signed into an app by a developer account.").font(.subheadline)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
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
