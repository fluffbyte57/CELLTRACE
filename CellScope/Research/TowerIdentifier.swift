import Foundation

/// Which site a cell belongs to. All sectors on one LTE site share the first 20 bits of the cell ID.
struct SiteID: Hashable, Sendable {
    var isNR: Bool
    var number: Int

    /// LTE cell IDs have 28 bits, 5G ones 36. The site part of a 5G ID is 22 to 32 bits long and each carrier
    /// chooses, so 24 is an assumption and 5G site matches are reported as less certain.
    static let assumedNRBits = 24

    init?(cellID: Int?, band: String? = nil, radio: String? = nil) {
        guard let cellID, cellID > 0, cellID <= 68_719_476_735 else { return nil }
        let tag = (radio ?? "").uppercased()
        isNR = cellID > 268_435_455 || band?.lowercased().hasPrefix("n") == true || tag == "NR" || tag.hasPrefix("5G")
        // 2G and 3G IDs do not follow this layout.
        if ["GSM", "UMTS", "CDMA", "WCDMA"].contains(tag) { return nil }
        number = isNR ? cellID >> (36 - Self.assumedNRBits) : cellID >> 8
    }

    /// Every cell ID that belongs to this site.
    var cellIDs: ClosedRange<Int> {
        let bits = isNR ? 36 - Self.assumedNRBits : 8
        return (number << bits)...((number << bits) | ((1 << bits) - 1))
    }

    var title: String { isNR ? "5G site \(number), assuming \(Self.assumedNRBits)-bit site IDs" : "eNodeB \(number)" }
}

/// A network such as Verizon's 311-480.
struct NetworkCode: Codable, Hashable, Sendable {
    var mcc: Int
    var mnc: Int

    init(mcc: Int, mnc: Int) { (self.mcc, self.mnc) = (mcc, mnc) }

    /// Reads "311-480", "311 480" or "311480".
    init?(_ s: String) {
        let parts = s.split { !$0.isNumber }.map(String.init)
        let joined = parts.count == 1 && (5...6).contains(parts[0].count) ? [String(parts[0].prefix(3)), String(parts[0].dropFirst(3))] : parts
        guard joined.count == 2, joined[0].count == 3, (2...3).contains(joined[1].count), let a = Int(joined[0]), let b = Int(joined[1]) else { return nil }
        self.init(mcc: a, mnc: b)
    }
}

/// Finds listed towers whose identifiers match a cell the user read in Field Test.
enum TowerIdentifier {
    enum Evidence: Int, Comparable, Sendable {
        /// Same site ID under an assumed 5G layout.
        case likelySite
        /// Another sector of the same LTE site.
        case sameSite
        case exactCell
        /// The user linked this cell to this tower.
        case taught
        static func < (a: Evidence, b: Evidence) -> Bool { a.rawValue < b.rawValue }
    }

    struct Match: Sendable {
        var evidence: Evidence
        var name: String?
        var position: GeoPoint
        /// Records combined, and how far apart they are listed. Crowd-sourced sectors rarely agree exactly.
        var records: Int
        var disagreement: Double
        /// Area codes differ. Carriers do renumber them, so this is a caution and not a rejection.
        var areaDiffers: Bool
        /// The records do not say which network they are for, so the numbers could belong to another carrier.
        var networkUnknown: Bool
    }

    /// A match farther than this from the phone is the same number reused elsewhere, or a bad record.
    static let farthest = 60_000.0

    static func match(_ reading: FieldTestReading, network: NetworkCode?, near phone: GeoPoint?,
                      in towers: [(tower: TowerRecord, isTaught: Bool)]) -> Match? {
        guard let cell = reading.cellID, let site = SiteID(cellID: cell, band: reading.band) else { return nil }
        var groups: [Evidence: [TowerRecord]] = [:]
        for (t, isTaught) in towers {
            guard let id = t.cellID, site.cellIDs.contains(id), SiteID(cellID: id, band: site.isNR ? "n" : nil, radio: t.radio) == site else { continue }
            if let network, let mcc = t.mcc, let mnc = t.mnc, NetworkCode(mcc: mcc, mnc: mnc) != network { continue }
            if let phone, phone.distance(to: t.position) > farthest { continue }
            let e: Evidence = isTaught && (id == cell || !site.isNR) ? .taught : id == cell ? .exactCell : site.isNR ? .likelySite : .sameSite
            groups[e, default: []].append(t)
        }
        guard let best = groups.keys.max(), let used = groups[best] else { return nil }
        // A sector's listed position leans towards where it was heard, so all sectors of the site are averaged.
        let all = best == .taught ? used : groups.filter { $0.key == best || $0.key == .sameSite }.flatMap(\.value)
        let frame = LocalFrame(origin: used[0].position)
        var sx = 0.0, sy = 0.0, sw = 0.0
        for t in all {
            let p = frame.toLocal(t.position), w = Double(min(50, max(1, t.samples ?? 1)))
            sx += p.x * w; sy += p.y * w; sw += w
        }
        let centre = frame.toGeo(x: sx / sw, y: sy / sw)
        return Match(evidence: best, name: used.lazy.compactMap(\.name).first, position: centre, records: all.count,
                     disagreement: all.map { centre.distance(to: $0.position) }.max() ?? 0,
                     areaDiffers: reading.areaCode.map { a in used.allSatisfy { $0.areaCode != nil && $0.areaCode != a } } ?? false,
                     networkUnknown: best != .taught && (network == nil || used.allSatisfy { $0.mcc == nil || $0.mnc == nil }))
    }
}

/// Works out where a cell's antenna probably is from its strength at several places you have been, and
/// which listed tower fits best. An unlisted tower is always one of the possibilities.
enum SignalPattern {
    struct Reading: Hashable, Sendable {
        var position: GeoPoint
        var rsrp: Double
        /// Sectors differ in strength, so each cell's level is fitted separately.
        var cellID: Int
    }

    struct Result: Sendable {
        /// Probability per candidate, in the order given.
        var candidates: [Double]
        var unlisted: Double
        /// Best position ignoring the list, and the radius holding about 80% of the probability.
        var estimate: GeoPoint
        var radius: Double
        var places: Int
    }

    enum Problem: Error, Equatable { case tooFewPlaces(Int), tooClose }

    static let placesNeeded = 5, spanNeeded = 250.0

    static func analyse(_ readings: [Reading], candidates: [GeoPoint]) throws -> Result {
        guard let first = readings.first else { throw Problem.tooFewPlaces(0) }
        let frame = LocalFrame(origin: first.position)
        // Readings within 40 m share the same obstructions, so they count as one place.
        var bins: [[Int]: [(x: Double, y: Double, rsrp: Double)]] = [:]
        for r in readings {
            let p = frame.toLocal(r.position)
            bins[[Int((p.x / 40).rounded()), Int((p.y / 40).rounded()), r.cellID], default: []].append((p.x, p.y, r.rsrp))
        }
        var cells: [Int: [(x: Double, y: Double, rsrp: Double)]] = [:]
        for (key, v) in bins {
            let n = Double(v.count), sorted = v.map(\.rsrp).sorted()
            cells[key[2], default: []].append((v.reduce(0) { $0 + $1.x } / n, v.reduce(0) { $0 + $1.y } / n, sorted[sorted.count / 2]))
        }
        let groups = Array(cells.values), points = groups.flatMap { $0 }
        let places = Set(bins.keys.map { [$0[0], $0[1]] }).count
        guard places >= placesNeeded else { throw Problem.tooFewPlaces(places) }
        let xs = points.map(\.x), ys = points.map(\.y)
        let (x0, x1, y0, y1) = (xs.min()!, xs.max()!, ys.min()!, ys.max()!)
        guard hypot(x1 - x0, y1 - y0) >= spanNeeded else { throw Problem.tooClose }

        // Shadowing of 8 dB is typical. The level at one metre is roughly known, within about 10 dB.
        let variance = 64.0, level = -11.0, levelVariance = 100.0, exponents = [2.6, 3.0, 3.4, 3.8]
        func likelihood(_ x: Double, _ y: Double) -> [Double] {
            exponents.map { n in
                var total = 0.0
                for g in groups {
                    let k = Double(g.count)
                    var sum = 0.0, squares = 0.0
                    for p in g {
                        let d = max(30, hypot(p.x - x, p.y - y)), r = p.rsrp + 10 * n * log10(d) - level
                        sum += r; squares += r * r
                    }
                    let mean = sum / k
                    total -= (squares - k * mean * mean) / (2 * variance) + k * mean * mean / (2 * (variance + k * levelVariance))
                }
                return total
            }
        }

        let margin = max(3000, 1.5 * hypot(x1 - x0, y1 - y0)), n = 60
        var grid: [(x: Double, y: Double, l: [Double])] = []
        grid.reserveCapacity(n * n)
        for i in 0..<n {
            for j in 0..<n {
                let x = x0 - margin + (x1 - x0 + 2 * margin) * (Double(i) + 0.5) / Double(n)
                let y = y0 - margin + (y1 - y0 + 2 * margin) * (Double(j) + 0.5) / Double(n)
                grid.append((x, y, likelihood(x, y)))
            }
        }
        let local = candidates.map(frame.toLocal)
        let inside = local.map { $0.x > x0 - margin && $0.x < x1 + margin && $0.y > y0 - margin && $0.y < y1 + margin }
        let listed = local.enumerated().map { inside[$0.offset] ? likelihood($0.element.x, $0.element.y) : [] }
        let top = max(grid.lazy.flatMap(\.l).max() ?? 0, listed.lazy.flatMap { $0 }.max() ?? -.infinity)
        func weight(_ l: [Double]) -> Double { l.reduce(0) { $0 + exp($1 - top) } }

        let g = grid.map { weight($0.l) }, gTotal = g.reduce(0, +)
        let c = listed.map(weight), count = Double(max(1, inside.filter { $0 }.count))
        // Even odds at the start that the right tower is in the list at all.
        let unlisted = 0.5 * gTotal / Double(grid.count), listedTotal = c.reduce(0) { $0 + 0.5 * $1 / count }
        let total = unlisted + listedTotal

        let ex = zip(grid, g).reduce(0) { $0 + $1.0.x * $1.1 } / gTotal, ey = zip(grid, g).reduce(0) { $0 + $1.0.y * $1.1 } / gTotal
        var sum = 0.0, radius = margin
        for e in zip(grid, g).map({ (d: hypot($0.0.x - ex, $0.0.y - ey), w: $0.1) }).sorted(by: { $0.d < $1.d }) {
            sum += e.w
            if sum >= 0.8 * gTotal { radius = e.d; break }
        }
        return Result(candidates: c.map { 0.5 * $0 / count / total }, unlisted: unlisted / total,
                      estimate: frame.toGeo(x: ex, y: ey), radius: radius, places: places)
    }
}
