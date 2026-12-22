import Foundation

/// What the user's second phone reported about itself, from its own shortcut or from CellScope Link on Android.
struct TestPhoneReport: Codable, Hashable, Sendable, Identifiable {
    struct Neighbour: Codable, Hashable, Sendable { var pci: Int; var arfcn: Int?; var rsrp: Double }
    enum Route: String, Codable, Sendable { case text = "text message", wifi = "Wi-Fi", bluetooth = "Bluetooth" }

    var id = UUID()
    /// When this phone received it, and when the other one sent it if it said so. Texts can be late.
    var received: Date
    var sent: Date?
    var route = Route.text
    var position: GeoPoint?
    var accuracy: Double?
    /// Seconds between the position fix and sending.
    var fixAge: Double?
    var carrier: String?
    var radio: String?
    var bars: Int?
    /// Only Android gives an app these. They are what that phone's modem reported.
    var cell = FieldTestReading()
    var network: NetworkCode?
    /// LTE steps, not metres.
    var timingAdvance: Int?
    var neighbours: [Neighbour] = []
    var battery: String?
    var model: String?
    var wifi: String?
    /// Goes up by one each time an Android phone starts, which is how a restart is recognised.
    var bootCount: Int?
    var booted: Date?
    var hasSIM: Bool?
    /// True when the phone only hears the cell, such as without a SIM. Optional, so older saved reports still open.
    var onlyHears: Bool?
    /// Worked out on this phone from tower positions, never sent by the other one.
    var estimate: CellLocator.Estimate?

    /// The best place to put it on a map.
    var place: GeoPoint? { position ?? estimate?.center }

    enum Problem: Error, Equatable { case wrongCode, noPosition }

    /// The text for the other phone's shortcut. Its owner replaces each word in brackets with a Shortcuts variable.
    static func template(code: String) -> String {
        "CellScope \(code)\nlat: [Latitude]\nlon: [Longitude]\ncarrier: [Carrier Name]\nradio: [Radio Technology]\nbars: [Number of Signal Bars]"
    }

    /// The code ties reports to one paired phone, so other texts are ignored.
    static func parse(_ text: String, code: String, received: Date = .now) throws -> TestPhoneReport {
        guard !code.isEmpty, text.uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(Substring(code.uppercased())) else { throw Problem.wrongCode }
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            // An untouched "[Latitude]" means that variable was never connected.
            guard parts.count == 2, !parts[1].isEmpty, !parts[1].hasPrefix("[") else { continue }
            values[parts[0].lowercased()] = String(parts[1].prefix(400))
        }
        // Some regions write 41,5 for 41.5.
        func number(_ key: String) -> Double? { values[key].flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) }.flatMap { $0.isFinite ? $0 : nil } }
        func int(_ key: String) -> Int? { values[key].flatMap { Int($0) } }
        func words(_ key: String) -> String? { values[key].map { String($0.prefix(80)) } }

        var r = TestPhoneReport(received: received)
        if let lat = number("lat"), let lon = number("lon") {
            let p = GeoPoint(latitude: lat, longitude: lon)
            if p.isValid, !(lat == 0 && lon == 0) { r.position = p }
        }
        r.accuracy = number("acc").flatMap { $0 > 0 ? $0 : nil }
        r.fixAge = number("age").flatMap { $0 >= 0 ? $0 : nil }
        // A clock that is far out is ignored.
        r.sent = number("sent").map { Date(timeIntervalSince1970: $0) }.flatMap { abs($0.timeIntervalSince(received)) < 7 * 86_400 ? min($0, received) : nil }
        (r.carrier, r.radio, r.battery, r.model, r.wifi) = (words("carrier"), words("radio"), words("battery"), words("model"), words("wifi"))
        r.bars = int("bars").flatMap { (0...5).contains($0) ? $0 : nil }
        r.network = values["net"].flatMap(NetworkCode.init)
        r.cell = FieldTestReading(cellID: int("cell"), areaCode: int("tac"), pci: int("pci"), arfcn: int("arfcn"), rsrp: number("rsrp"),
                                  rsrq: number("rsrq"), sinr: number("sinr"), band: words("band"))
        if !r.cell.problems.isEmpty { r.cell = FieldTestReading() }
        r.bootCount = int("boots").flatMap { $0 >= 0 ? $0 : nil }
        r.booted = number("boot").map { min(Date(timeIntervalSince1970: $0), received) }
        r.hasSIM = values["sim"].map { $0 != "none" }
        r.onlyHears = values["svc"].map { $0 == "none" }
        r.timingAdvance = int("ta").flatMap { (0...1282).contains($0) ? $0 : nil }
        r.neighbours = (values["near"] ?? "").split(separator: ";").prefix(12).compactMap {
            let p = $0.split(separator: "/", omittingEmptySubsequences: false)
            guard p.count == 3, let pci = Int(p[0]), (0...1007).contains(pci), let rsrp = Double(p[2]), (-156 ... -31).contains(rsrp) else { return nil }
            return Neighbour(pci: pci, arfcn: Int(p[1]), rsrp: rsrp)
        }
        // An Android phone that was just switched on may know neither yet, and that is still worth reporting.
        guard r.position != nil || r.cell.cellID != nil || r.bootCount != nil else { throw Problem.noPosition }
        return r
    }

    /// Avoids characters that are easy to mix up when typed by hand. Twelve of them, because the code is also an encryption key.
    static func newCode() -> String { String((0..<12).map { _ in "ABCDEFGHJKMNPQRSTUVWXYZ23456789".randomElement()! }) }
}
