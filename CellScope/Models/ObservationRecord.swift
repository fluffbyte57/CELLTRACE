import Foundation

enum ObservationTrigger: String, Codable, Sendable, CaseIterable {
    case sessionStart, resumed, networkChange, movement, heartbeat, manual, fieldTest, shortcut

    var title: String {
        switch self {
        case .sessionStart: "Session start"
        case .resumed: "Resumed"
        case .networkChange: "Network change"
        case .movement: "Movement"
        case .heartbeat: "Heartbeat"
        case .manual: "Manual mark"
        case .fieldTest: "Field Test entry"
        case .shortcut: "Shortcuts reading"
        }
    }
}

/// Values from Apple's built-in Field Test screen (dial *3001#12345#), typed in or read from the user's
/// screenshot. CellScope cannot read the modem itself, so they are always labelled user-entered.
struct FieldTestReading: Codable, Hashable, Sendable {
    var cellID: Int?
    var areaCode: Int?
    var pci: Int?
    var arfcn: Int?
    var rsrp: Double?
    var rsrq: Double?
    var sinr: Double?
    /// Such as "B66" for LTE or "n77" for 5G.
    var band: String?

    var isEmpty: Bool {
        cellID == nil && areaCode == nil && pci == nil && arfcn == nil && rsrp == nil && rsrq == nil && sinr == nil && band == nil
    }

    /// Fills gaps from another page of the same screen. Values already present win.
    mutating func fill(from o: FieldTestReading) {
        cellID = cellID ?? o.cellID; areaCode = areaCode ?? o.areaCode; pci = pci ?? o.pci; arfcn = arfcn ?? o.arfcn
        rsrp = rsrp ?? o.rsrp; rsrq = rsrq ?? o.rsrq; sinr = sinr ?? o.sinr; band = band ?? o.band
    }

    /// False when two pages plainly show different cells.
    func canBeSameCell(as o: FieldTestReading) -> Bool {
        func agree<T: Equatable>(_ a: T?, _ b: T?) -> Bool { a == nil || b == nil || a == b }
        return agree(cellID, o.cellID) && agree(pci, o.pci) && agree(arfcn, o.arfcn) && agree(band, o.band)
    }

    /// 3GPP reporting ranges; anything outside is almost certainly a typing mistake.
    var problems: [String] {
        var p: [String] = []
        func check<T: Comparable>(_ v: T?, _ r: ClosedRange<T>, _ name: String) {
            if let v, !r.contains(v) { p.append("\(name) should be \(r.lowerBound) to \(r.upperBound)") }
        }
        check(cellID, 0...68_719_476_735, "Cell ID")
        check(areaCode, 0...16_777_215, "TAC")
        check(pci, 0...1007, "PCI")
        check(arfcn, 0...3_279_165, "ARFCN")
        check(rsrp, -156 ... -31, "RSRP")
        check(rsrq, -43...20, "RSRQ")
        check(sinr, -23...40, "SINR")
        return p
    }

    /// An LTE cell identity is 28 bits: 20 bits of eNodeB ID and 8 bits of cell (sector) ID.
    static func splitLTE(cellID: Int) -> (eNodeB: Int, sector: Int)? {
        (0...268_435_455).contains(cellID) ? (cellID >> 8, cellID & 0xFF) : nil
    }
}

/// What Apple's own Shortcuts action "Get Network Details" reported and the user's shortcut passed on.
/// iOS gives Shortcuts a few values that it withholds from apps, including live signal bars.
struct ShortcutReading: Codable, Hashable, Sendable {
    var bars: Int?
    var radioTechnology: String?
    var carrierName: String?
    var countryCode: String?
    var isRoaming: Bool?

    var summary: String {
        [bars.map { "\($0) \($0 == 1 ? "bar" : "bars")" }, radioTechnology, carrierName, isRoaming == true ? "roaming" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

/// One observation in portable form. This is exactly what is exported.
struct ObservationRecord: Codable, Hashable, Sendable, Identifiable {
    var id = UUID()
    var sessionID: UUID
    var timestamp: Date
    var trigger: ObservationTrigger
    var changeSummary: String?

    // Core Location. nil = not available at that moment.
    var latitude: Double?
    var longitude: Double?
    var horizontalAccuracy: Double?
    var altitude: Double?
    var verticalAccuracy: Double?
    var speed: Double?
    var course: Double?
    /// When the fix was taken; may be earlier than `timestamp`.
    var locationTimestamp: Date?
    var locationIsSimulated: Bool = false

    // CoreTelephony / Network
    var radioTechnology: String?
    var services: [CellularService] = []
    var dataServiceID: String?
    var serviceState: ServiceState = .notReported
    var pathStatus: String?
    var pathInterface: String?
    var isExpensive: Bool?
    var isConstrained: Bool?
    var cellularLinkQuality: String?

    // Carrier: measured only if iOS ever returns a real value; otherwise the user's own label.
    var carrierName: String?
    var carrierSource: Provenance?

    var fieldTest: FieldTestReading?
    var shortcut: ShortcutReading?
    var note: String?

    var point: GeoPoint? {
        guard let latitude, let longitude else { return nil }
        return GeoPoint(latitude: latitude, longitude: longitude)
    }

    var technology: RadioTechnology? { radioTechnology.map(RadioTechnology.init(rawValue:)) }

    mutating func apply(_ s: CellularSnapshot, carrierLabel: String?) {
        radioTechnology = s.activeTechnology
        services = s.services
        dataServiceID = s.dataServiceID
        serviceState = s.serviceState
        pathStatus = s.path?.status
        pathInterface = s.path?.interface
        isExpensive = s.path?.isExpensive
        isConstrained = s.path?.isConstrained
        cellularLinkQuality = s.cellularLinkQuality
        if let measured = s.carrier.name {
            (carrierName, carrierSource) = (measured, .measured)
        } else if let label = carrierLabel?.trimmingCharacters(in: .whitespaces), !label.isEmpty {
            (carrierName, carrierSource) = (label, .userEntered)
        }
    }
}

/// A stretch of time during which consecutive observations agree on the radio technology.
struct TechnologyInterval: Hashable, Sendable, Identifiable {
    var technology: String?
    var start: Date
    var end: Date
    var id: Date { start }

    /// Joins consecutive observations no more than `maxGap` apart. Longer gaps and pauses stay
    /// blank: nothing was observed, so nothing is claimed.
    static func build(from records: [ObservationRecord], maxGap: TimeInterval) -> [TechnologyInterval] {
        var out: [TechnologyInterval] = []
        for r in records.sorted(by: { $0.timestamp < $1.timestamp }) {
            if var last = out.last, r.trigger != .resumed, r.timestamp.timeIntervalSince(last.end) <= maxGap {
                last.end = r.timestamp
                out[out.count - 1] = last
                if last.technology == r.radioTechnology { continue }
            }
            out.append(TechnologyInterval(technology: r.radioTechnology, start: r.timestamp, end: r.timestamp))
        }
        return out
    }
}
