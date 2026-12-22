import Foundation

/// What the user's second phone texted from its own shortcut. It holds only what that phone's Shortcuts app gave.
struct TestPhoneReport: Codable, Hashable, Sendable, Identifiable {
    var id = UUID()
    /// When this phone received it. Texts can be late, so this is not when the other phone connected.
    var received: Date
    var position: GeoPoint
    var carrier: String?
    var radio: String?
    var bars: Int?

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
            values[parts[0].lowercased()] = String(parts[1].prefix(60))
        }
        // Some regions write 41,5 for 41.5.
        func number(_ key: String) -> Double? { values[key].flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) } }
        guard let lat = number("lat"), let lon = number("lon") else { throw Problem.noPosition }
        let p = GeoPoint(latitude: lat, longitude: lon)
        guard p.isValid, !(lat == 0 && lon == 0) else { throw Problem.noPosition }
        return TestPhoneReport(received: received, position: p, carrier: values["carrier"], radio: values["radio"],
                               bars: number("bars").flatMap { (0...5).contains($0) ? Int($0) : nil })
    }

    /// Avoids characters that are easy to mix up when typed by hand.
    static func newCode() -> String { String((0..<8).map { _ in "ABCDEFGHJKMNPQRSTUVWXYZ23456789".randomElement()! }) }
}
