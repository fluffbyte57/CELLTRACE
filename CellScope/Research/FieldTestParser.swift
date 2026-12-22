import Foundation

/// A piece of recognised text and where it sat on the screenshot, 0 to 1 from the top left.
struct ScreenText: Hashable, Sendable {
    var text: String
    var x: Double
    var y: Double
    var height: Double
}

/// Picks known fields out of text recognised in a Field Test screenshot. Labels differ between iOS
/// versions and modems, so several spellings are accepted and anything else is ignored.
/// The result is a draft: the user checks it before it is saved.
enum FieldTestParser {
    static func parse(_ items: [ScreenText]) -> FieldTestReading { parse(rows: rows(items)) }

    /// Groups text into lines, because a label and its value are recognised separately.
    static func rows(_ items: [ScreenText]) -> [String] {
        var lines: [[ScreenText]] = []
        for item in items.sorted(by: { $0.y < $1.y }) {
            if let first = lines.last?.first, abs(item.y - first.y) < max(item.height, first.height) * 0.6 {
                lines[lines.count - 1].append(item)
            } else { lines.append([item]) }
        }
        return lines.map { $0.sorted { $0.x < $1.x }.map(\.text).joined(separator: " ") }
    }

    static func parse(rows: [String]) -> FieldTestReading {
        var r = FieldTestReading()
        // "NR" also appears in labels such as "NR-ARFCN", so any mention marks the screen as 5G.
        let isNR = rows.contains { $0.range(of: #"\b(NR|5G)\b|NRARFCN"#, options: [.regularExpression, .caseInsensitive]) != nil }
        for (i, raw) in rows.enumerated() {
            let row = raw.replacingOccurrences(of: "[−–—]", with: "-", options: .regularExpression)
            guard let (field, rest) = label(in: row) else { continue }
            // A value may sit on the line below its label.
            let next = i + 1 < rows.count && label(in: rows[i + 1]) == nil ? rows[i + 1].replacingOccurrences(of: "[−–—]", with: "-", options: .regularExpression) : ""
            if field == .band {
                if r.band == nil { r.band = band(rest, isNR) ?? band(next, isNR) }
                continue
            }
            guard let v = number(rest) ?? number(next) else { continue }
            let whole = Int(exactly: v)
            switch field {
            case .pci: r.pci = r.pci ?? whole
            case .cell: r.cellID = r.cellID ?? whole
            case .area: r.areaCode = r.areaCode ?? whole
            case .arfcn: r.arfcn = r.arfcn ?? whole
            case .rsrp: r.rsrp = r.rsrp ?? v
            case .rsrq: r.rsrq = r.rsrq ?? v
            case .sinr: r.sinr = r.sinr ?? v
            case .band: break
            }
        }
        return r
    }

    private enum Field { case pci, cell, area, arfcn, rsrp, rsrq, sinr, band }

    /// Order matters: "Physical Cell ID" must be tried before "Cell ID".
    private static let labels: [(Field, String)] = [
        (.pci, #"phy(s|sical)?[ _]?(layer )?cell[ _]?(id|identity)|\bn?pci\b"#),
        (.arfcn, #"(dl[ _-]?)?(e|nr[ _-]?|u)?arfcn([ _-]?dl)?"#),
        (.area, #"\btac\b|tracking[ _]area([ _]code)?"#),
        (.cell, #"(nr[ _]?|e?utra[ _]?)?cell[ _]?(id|identity)\b|\bn?e?ci\b"#),
        (.rsrp, #"(ss[ _-]?)?rsrp[ _]?[0-3]?\b"#),
        (.rsrq, #"(ss[ _-]?)?rsrq[ _]?[0-3]?\b"#),
        (.sinr, #"(ss[ _-]?)?(sinr|snr)[ _]?[0-3]?\b"#),
        (.band, #"(freq[ _]?)?band([ _]?ind(icator)?|[ _]?info)?\b(?![ _-]?width)"#),
    ]

    private static func label(in row: String) -> (Field, String)? {
        for (field, pattern) in labels {
            if let m = row.range(of: pattern, options: [.regularExpression, .caseInsensitive]) { return (field, String(row[m.upperBound...])) }
        }
        return nil
    }

    private static func number(_ s: String) -> Double? {
        s.range(of: #"-?\s?\d+(\.\d+)?"#, options: .regularExpression).flatMap { Double(s[$0].filter { !$0.isWhitespace }) }
    }

    private static func band(_ s: String, _ isNR: Bool) -> String? {
        guard let m = s.range(of: #"\b[nNbB]?\d{1,3}\b"#, options: .regularExpression) else { return nil }
        let text = s[m].lowercased(), digits = text.filter(\.isNumber)
        // Bands 77 and up exist only in 5G in the US.
        let nr = text.hasPrefix("n") || (!text.hasPrefix("b") && (isNR || (Int(digits) ?? 0) >= 77))
        return (nr ? "n" : "B") + digits
    }
}
