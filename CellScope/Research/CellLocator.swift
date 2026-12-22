import Foundation

/// Where a phone probably is, judged only from towers with known positions and how strongly it hears them.
enum CellLocator {
    struct Heard: Hashable, Sendable {
        var tower: GeoPoint
        var rsrp: Double?
        /// Metres from the timing advance, when the phone reported one.
        var ranging: Double?
    }

    struct Estimate: Codable, Hashable, Sendable {
        var center: GeoPoint
        /// Holds about 80% of the probability.
        var radius: Double
        var towers: Int
    }

    /// The first entry is the tower in use. Crowd-sourced tower positions are themselves a few hundred metres out.
    static func estimate(_ heard: [Heard], towerError: Double = 300) -> Estimate? {
        guard let serving = heard.first else { return nil }
        let frame = LocalFrame(origin: serving.tower)
        // Several sectors of one site say little more than one, so only the strongest per spot is used.
        var used: [(x: Double, y: Double, h: Heard)] = []
        for h in heard {
            let p = frame.toLocal(h.tower)
            if !used.contains(where: { hypot($0.x - p.x, $0.y - p.y) < 150 }) { used.append((p.x, p.y, h)) }
        }
        // Transmit power, buildings and the user's hand leave about 10 dB of doubt per tower.
        let variance = 10.0 * 10, level = -11.0, exponents = [2.8, 3.2, 3.6]
        func weight(_ x: Double, _ y: Double) -> Double {
            var total = 0.0
            for n in exponents {
                var l = 0.0
                for (i, u) in used.enumerated() {
                    let d = max(60, hypot(x - u.x, y - u.y))
                    if let r = u.h.rsrp {
                        let miss = r - (level - 10 * n * log10(d))
                        l -= miss * miss / (2 * variance)
                    }
                    if let t = u.h.ranging {
                        // Reflections make the path longer than the distance, so being nearer is more forgivable.
                        let miss = d - t, spread = (miss > 0 ? 120.0 : 250.0)
                        l -= miss * miss / (2 * spread * spread)
                    } else if i == 0 {
                        // Phones usually use a tower near them. The 1.5 was chosen so that the radius holds about 80% in simulation.
                        l -= 1.5 * log(d) + d * d / (2 * 6000.0 * 6000)
                    }
                }
                total += exp(l)
            }
            return total
        }
        // A coarse map first, then a finer one around the likely part.
        var centre = (x: 0.0, y: 0.0), half = 12_000.0, radius = half
        for _ in 0..<3 {
            let n = 60, step = 2 * half / Double(n)
            var cells: [(x: Double, y: Double, w: Double)] = []
            cells.reserveCapacity(n * n)
            var sum = 0.0, sx = 0.0, sy = 0.0
            for i in 0..<n {
                for j in 0..<n {
                    let x = centre.x - half + (Double(i) + 0.5) * step, y = centre.y - half + (Double(j) + 0.5) * step, w = weight(x, y)
                    cells.append((x, y, w))
                    sum += w; sx += w * x; sy += w * y
                }
            }
            guard sum > 0 else { return nil }
            centre = (sx / sum, sy / sum)
            let far = cells.map { (d: hypot($0.x - centre.x, $0.y - centre.y), w: $0.w) }.sorted { $0.d < $1.d }
            var reached = 0.0
            for f in far { reached += f.w; radius = f.d; if reached >= 0.8 * sum { break } }
            half = min(half, max(600, radius * 3))
        }
        return Estimate(center: frame.toGeo(x: centre.x, y: centre.y), radius: (radius * radius + towerError * towerError).squareRoot(), towers: used.count)
    }

    /// Phones report neighbours by PCI only. PCIs repeat, so one counts only if every listed cell
    /// near the serving tower with that PCI is at the same place.
    static func neighbour(pci: Int, near serving: GeoPoint, network: NetworkCode?, in towers: [TowerRecord]) -> GeoPoint? {
        let hits = towers.filter { t in
            if let network, let mcc = t.mcc, let mnc = t.mnc, NetworkCode(mcc: mcc, mnc: mnc) != network { return false }
            return t.pci == pci && serving.distance(to: t.position) < 10_000
        }
        guard let first = hits.first?.position, hits.allSatisfy({ first.distance(to: $0.position) < 800 }) else { return nil }
        let frame = LocalFrame(origin: first), points = hits.map { frame.toLocal($0.position) }, n = Double(points.count)
        return frame.toGeo(x: points.reduce(0) { $0 + $1.x } / n, y: points.reduce(0) { $0 + $1.y } / n)
    }
}
