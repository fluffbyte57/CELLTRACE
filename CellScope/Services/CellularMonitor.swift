import CoreTelephony
import Foundation
import Network
import Observation

struct NetworkEvent: Identifiable, Hashable {
    let id = UUID()
    let date: Date
    let summary: String
}

/// Watches every cellular value iOS exposes publicly. Entirely event-driven: nothing is polled.
@MainActor
@Observable
final class CellularMonitor: NSObject {
    private(set) var snapshot = CellularSnapshot()
    private(set) var events: [NetworkEvent] = []
    private(set) var lastUpdated: Date?
    /// Exactly what the deprecated CTCarrier API returned, shown as evidence in the UI.
    private(set) var rawCarrierProbe = "not queried"
    private(set) var isLinkQualitySupported = false

    /// Called immediately with a summary of each genuine change.
    @ObservationIgnored var onChange: ((String) -> Void)?

    // One long-lived instance; CTTelephonyNetworkInfo is not meant to be recreated per query.
    @ObservationIgnored private let telephony = CTTelephonyNetworkInfo()
    @ObservationIgnored private let cellularData = CTCellularData()
    @ObservationIgnored private let defaultPath = NWPathMonitor()
    @ObservationIgnored private let cellularPath = nw_path_monitor_create_with_type(nw_interface_type_cellular)
    @ObservationIgnored private var started = false

    func start() {
        guard !started else { return }
        started = true

        telephony.delegate = self
        // iOS may post this on any thread; `.main` brings it back to the main actor.
        NotificationCenter.default.addObserver(forName: .CTServiceRadioAccessTechnologyDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        cellularData.cellularDataRestrictionDidUpdateNotifier = { [weak self] state in
            Task { @MainActor in self?.update { $0.cellularDataRestricted = Self.restricted(state) } }
        }
        defaultPath.pathUpdateHandler = { [weak self] path in
            let info = Self.describe(path)
            Task { @MainActor in self?.update { $0.path = info } }
        }
        defaultPath.start(queue: .main)

        if #available(iOS 26.0, *) { isLinkQualitySupported = true }
        nw_path_monitor_set_queue(cellularPath, .main)
        nw_path_monitor_set_update_handler(cellularPath) { [weak self] path in
            let available = nw_path_get_status(path) == nw_path_status_satisfied
            let quality = Self.linkQuality(path)
            Task { @MainActor in
                self?.update { $0.cellularPathAvailable = available; $0.cellularLinkQuality = quality }
            }
        }
        nw_path_monitor_start(cellularPath)

        probeCarrier()
        refresh(initial: true)
    }

    /// Re-reads CoreTelephony. Also called on return to the foreground, since iOS may not
    /// deliver notifications while the app is suspended.
    func refresh(initial: Bool = false) {
        let technologies = telephony.serviceCurrentRadioAccessTechnology ?? [:]
        let dataID = telephony.dataServiceIdentifier
        update(initial: initial) {
            $0.services = technologies.map { CellularService(id: $0.key, technology: $0.value.isEmpty ? nil : $0.value) }.sorted { $0.id < $1.id }
            $0.dataServiceID = dataID
        }
    }

    private func update(initial: Bool = false, _ mutate: (inout CellularSnapshot) -> Void) {
        var next = snapshot
        mutate(&next)
        lastUpdated = .now
        guard next != snapshot else { return }
        let changes = initial ? [] : next.changes(since: snapshot)
        snapshot = next
        guard !changes.isEmpty else { return }
        let summary = changes.joined(separator: "; ")
        events.insert(NetworkEvent(date: .now, summary: summary), at: 0)
        if events.count > 100 { events.removeLast() }
        onChange?(summary)
    }

    /// CTCarrier has been deprecated since iOS 16 and returns placeholders since 16.4. It is still
    /// queried once so the app shows what this iPhone really returned instead of asserting it.
    /// This is the source of the project's one expected deprecation warning.
    private func probeCarrier() {
        let carriers = telephony.serviceSubscriberCellularProviders ?? [:]
        guard !carriers.isEmpty else { rawCarrierProbe = "no entries"; return }
        rawCarrierProbe = carriers.sorted { $0.key < $1.key }.map { _, c in
            "name=\(c.carrierName ?? "nil"), MCC=\(c.mobileCountryCode ?? "nil"), MNC=\(c.mobileNetworkCode ?? "nil")"
        }.joined(separator: "\n")
        let carrier = telephony.dataServiceIdentifier.flatMap { carriers[$0] } ?? (carriers.count == 1 ? carriers.values.first : nil)
        update(initial: true) {
            $0.carrier = CarrierInfo(name: CarrierInfo.clean(carrier?.carrierName), mcc: CarrierInfo.clean(carrier?.mobileCountryCode),
                                     mnc: CarrierInfo.clean(carrier?.mobileNetworkCode), isoCountry: CarrierInfo.clean(carrier?.isoCountryCode))
        }
    }

    // MARK: - Decoding

    private nonisolated static func restricted(_ state: CTCellularDataRestrictedState) -> Bool? {
        switch state {
        case .restricted: true
        case .notRestricted: false
        default: nil
        }
    }

    private nonisolated static func describe(_ path: NWPath) -> PathInfo {
        let status: String
        switch path.status {
        case .satisfied: status = "satisfied"
        case .unsatisfied: status = "unsatisfied"
        case .requiresConnection: status = "requiresConnection"
        @unknown default: status = "unknown"
        }
        let interface: String
        if path.status != .satisfied { interface = "none" }
        else if path.usesInterfaceType(.wifi) { interface = "wifi" }
        else if path.usesInterfaceType(.cellular) { interface = "cellular" }
        else if path.usesInterfaceType(.wiredEthernet) { interface = "wired" }
        else { interface = "other" }
        return PathInfo(status: status, interface: interface, isExpensive: path.isExpensive, isConstrained: path.isConstrained)
    }

    private nonisolated static func linkQuality(_ path: nw_path_t) -> String? {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let q = nw_path_get_link_quality(path)
            if q == nw_link_quality_good { return "good" }
            if q == nw_link_quality_moderate { return "moderate" }
            if q == nw_link_quality_minimal { return "minimal" }
        }
        #endif
        return nil
    }
}

extension CellularMonitor: CTTelephonyNetworkInfoDelegate {
    nonisolated func dataServiceIdentifierDidChange(_ identifier: String) {
        Task { @MainActor in self.refresh() }
    }
}
