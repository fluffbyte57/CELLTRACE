import SwiftData
import SwiftUI

extension CellularMonitor {
    func carrierField(label: String) -> FieldValue {
        if let name = snapshot.carrier.name { return .value(name) }
        let label = label.trimmingCharacters(in: .whitespaces)
        return label.isEmpty ? .restricted : .value(label, .userEntered)
    }

    var linkQualityField: FieldValue {
        FieldValue(snapshot.cellularLinkQuality?.capitalized, else: isLinkQualitySupported ? "No measurement" : "Needs iOS 26")
    }
}

struct CellularView: View {
    @Environment(CellularMonitor.self) private var cellular
    @AppStorage(Preferences.carrierLabelKey) private var carrierLabel = ""

    var body: some View {
        NavigationStack {
            Screen(title: "Cellular") {
                services
                network
                carrier
                ShortcutPanel()
                SignalPanel()
                PhoneNumberPanel()
                log
                NavigationLink { APICatalogView() } label: {
                    Panel {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("API availability").font(.headline)
                                Note("What iOS lets apps read, what it withholds, and the alternatives.")
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(Theme.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var services: some View {
        let s = cellular.snapshot
        return Panel(title: "Services") {
            if s.services.isEmpty {
                Note("iOS lists no cellular services right now. This happens in airplane mode, without an active SIM, or without coverage. It does not prove there is no cellular connection.")
            }
            ForEach(Array(s.services.enumerated()), id: \.element.id) { index, service in
                let tech = service.technology.map(RadioTechnology.init(rawValue:))
                if index > 0 { Hairline() }
                HStack(alignment: .top, spacing: 12) {
                    TechnologyTag(technology: tech)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tech?.name ?? "No technology reported").font(.subheadline.weight(.medium))
                        if let tech { Note(tech.detail); Text(tech.rawValue).font(.caption.monospaced()).foregroundStyle(Theme.secondary) }
                        Text("Service key \(service.id)").font(.caption.monospaced()).foregroundStyle(Theme.secondary)
                    }
                    Spacer()
                    if service.id == s.dataServiceID { Text("Data").font(.caption.weight(.semibold)).foregroundStyle(Theme.good) }
                }
                .padding(.vertical, 8)
            }
            Hairline()
            FieldRow("Service entries", .value(String(s.services.count)))
            Hairline()
            FieldRow("Active data service", FieldValue(s.dataServiceID))
        }
    }

    private var network: some View {
        let s = cellular.snapshot
        return Panel(title: "Network state") {
            FieldRow("Service state", .value(s.serviceState.title, .derived), detail: s.serviceState.explanation)
            Hairline()
            FieldRow("Default route", FieldValue(s.path.map { $0.interface == "wifi" ? "Wi-Fi" : $0.interface.capitalized }, else: "Waiting"))
            Hairline()
            FieldRow("Cellular data path", FieldValue(s.cellularPathAvailable.map { $0 ? "Available" : "Not available" }, else: "Waiting"))
            Hairline()
            FieldRow("Link quality", cellular.linkQualityField, detail: "Apple's coarse estimate of the cellular link. Not RSRP, and not in dBm.")
            Hairline()
            FieldRow("Expensive", FieldValue(s.path.map { $0.isExpensive ? "Yes" : "No" }))
            Hairline()
            FieldRow("Low Data Mode", FieldValue(s.path.map { $0.isConstrained ? "On" : "Off" }))
            Hairline()
            FieldRow("Cellular data for this app", FieldValue(s.cellularDataRestricted.map { $0 ? "Turned off" : "Allowed" }, else: "Not reported"))
            if let t = cellular.lastUpdated {
                Text("Last report from iOS at \(Fmt.time(t))").font(.caption).monospacedDigit().foregroundStyle(Theme.secondary).padding(.top, 6)
            }
        }
    }

    private var carrier: some View {
        let c = cellular.snapshot.carrier
        return Panel(title: "Carrier") {
            FieldRow("Name", cellular.carrierField(label: carrierLabel))
            Hairline()
            FieldRow("Country code (MCC)", c.mcc.map { FieldValue.value($0) } ?? .restricted)
            Hairline()
            FieldRow("Network code (MNC)", c.mnc.map { FieldValue.value($0) } ?? .restricted)
            Hairline()
            FieldRow("ISO country", c.isoCountry.map { FieldValue.value($0) } ?? .restricted)
            Hairline()
            HStack {
                Text("Your label").foregroundStyle(Theme.secondary)
                TextField("Carrier name", text: $carrierLabel).multilineTextAlignment(.trailing).autocorrectionDisabled()
            }
            .font(.subheadline).padding(.vertical, 10)
            Note("Apple deprecated carrier details in iOS 16 with no replacement, and later versions return placeholders. A label you type is saved with new observations and marked user-entered.")
            DisclosureGroup("What iOS returned") {
                Text(cellular.rawCarrierProbe).font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
            }
            .font(.footnote).padding(.top, 8)
        }
    }

    private var log: some View {
        Panel(title: "Changes since launch") {
            if cellular.events.isEmpty { Note("No changes yet. Try toggling airplane mode or walking out of Wi-Fi range.") }
            ForEach(cellular.events.prefix(20)) { e in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(Fmt.time(e.date)).monospacedDigit().foregroundStyle(Theme.secondary)
                    Text(e.summary)
                    Spacer(minLength: 0)
                }
                .font(.footnote).padding(.vertical, 5)
            }
        }
    }
}

private struct SignalPanel: View {
    @Environment(SignalHistory.self) private var history

    var body: some View {
        Panel(title: "Signal bars, past day") {
            if let r = history.latest, r.total > 0 {
                ForEach(r.levels) { level in
                    let share = Double(level.count) / Double(r.total)
                    HStack(spacing: 10) {
                        Text(level.bars == 1 ? "1 bar" : "\(level.bars) bars").foregroundStyle(Theme.secondary).frame(width: 56, alignment: .leading)
                        GeometryReader { g in
                            UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4)
                                .fill(Theme.series).frame(width: max(2, g.size.width * share))
                        }
                        .frame(height: 12)
                        Text(share.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    .font(.footnote).padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
                Note("Reported by MetricKit for \(r.start.formatted(date: .abbreviated, time: .shortened)) to \(r.end.formatted(date: .abbreviated, time: .shortened)).").padding(.top, 6)
            } else {
                Note("No report yet. MetricKit is the only public API that reports signal bars. It delivers one summary at most every 24 hours, so check back after a day or two of use.")
            }
        }
    }
}

private struct PhoneNumberPanel: View {
    @State private var number = PhoneNumberVault.load() ?? ""
    @State private var failed = false

    var body: some View {
        Panel(title: "Phone number") {
            FieldRow("Reported by iOS", .restricted)
            Hairline()
            HStack {
                Text("Your reference").foregroundStyle(Theme.secondary)
                TextField("Optional", text: $number)
                    .keyboardType(.phonePad).textContentType(.telephoneNumber).multilineTextAlignment(.trailing)
            }
            .font(.subheadline).padding(.vertical, 10)
            .onChange(of: number) { failed = !PhoneNumberVault.save(number) }
            if failed { Text("The number could not be saved to the Keychain.").font(.caption).foregroundStyle(Theme.critical) }
            Note("No public API reveals the phone's own number. If you type it here it stays in this iPhone's Keychain. It is never exported, backed up to another device, or sent anywhere.")
        }
    }
}

struct APICatalogView: View {
    var body: some View {
        Screen(title: "API availability") {
            ForEach(APICapability.groups, id: \.title) { group in
                Panel(title: group.title) {
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Hairline() }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(item.name).font(.subheadline.weight(.medium))
                                Spacer()
                                Text(item.access.rawValue).font(.caption.weight(.medium)).foregroundStyle(item.access == .available ? Theme.good : Theme.caution)
                            }
                            Note(item.detail)
                            Text(item.source).font(.caption2.monospaced()).foregroundStyle(Theme.secondary)
                        }
                        .padding(.vertical, 9)
                    }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The latest reading passed in by the user's shortcut. Shortcuts may read live signal bars; apps may not.
private struct ShortcutPanel: View {
    @Query private var latest: [NetworkObservation]

    init() {
        var d = FetchDescriptor<NetworkObservation>(predicate: #Predicate { $0.triggerRaw == "shortcut" }, sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        d.fetchLimit = 1
        _latest = Query(d)
    }

    var body: some View {
        Panel(title: "Signal bars, through Shortcuts") {
            if let o = latest.first, let r = o.record?.shortcut {
                FieldRow("Latest reading", .value(r.summary, .external), detail: "\(o.timestamp.formatted(date: .abbreviated, time: .standard))")
                Hairline()
            } else { Note("Apple's Shortcuts app can read live signal bars and pass them to CellScope.") }
            NavigationLink("How to set it up") { MoreDataView() }.font(.subheadline).padding(.top, 10)
        }
    }
}
