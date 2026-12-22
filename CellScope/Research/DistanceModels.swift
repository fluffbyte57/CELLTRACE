import Foundation

/// A deliberately wide answer: the true distance should fall between these most of the time.
struct DistanceRange: Hashable, Sendable {
    /// Metres. 0 means "closer than the model can tell".
    var near: Double
    /// Metres. nil means "farther than the model is valid for".
    var far: Double?
}

/// A cellular band and its approximate downlink centre frequency.
struct CellBand: Hashable, Sendable, Identifiable {
    let id: String
    let gigahertz: Double

    /// Bands used by US carriers. "B" is LTE, "n" is 5G NR.
    static let all: [CellBand] = [
        ("B2", 1.96), ("B4", 2.13), ("B5", 0.88), ("B12", 0.74), ("B13", 0.75), ("B14", 0.76), ("B25", 1.96), ("B26", 0.88),
        ("B30", 2.36), ("B41", 2.59), ("B48", 3.6), ("B66", 2.15), ("B71", 0.63),
        ("n2", 1.96), ("n5", 0.88), ("n12", 0.74), ("n25", 1.96), ("n41", 2.59), ("n48", 3.6), ("n66", 2.15), ("n71", 0.63),
        ("n77", 3.7), ("n78", 3.55), ("n258", 25.9), ("n260", 38.5), ("n261", 27.9),
    ].map { CellBand(id: $0.0, gigahertz: $0.1) }

    static func named(_ s: String?) -> CellBand? { all.first { $0.id.lowercased() == s?.lowercased() } }

    /// The usual subcarrier spacing exponent µ (15 kHz × 2^µ), which sets the size of a timing-advance step.
    var numerology: Int { !id.hasPrefix("n") || gigahertz < 2.5 ? 0 : gigahertz < 7 ? 1 : 3 }
}

/// Turns RSRP into a distance range with the urban path-loss formulas of 3GPP TR 38.901, table 7.4.1-1.
///
/// The near end assumes the path is blocked, the far end assumes a clear line of sight, and both are
/// widened for shadowing and for transmit power the phone is never told. Those powers and body and
/// building losses are typical values chosen here, not measurements of any particular site.
enum SignalDistance {
    enum Site: String, CaseIterable, Identifiable, Sendable {
        case tower = "Tower or rooftop", smallCell = "Small cell on a pole"
        var id: String { rawValue }
        var height: Double { self == .tower ? 25 : 10 }
        /// Assumed radiated power per resource element including antenna gain, dBm.
        func power(_ gigahertz: Double) -> Double {
            switch self {
            case .tower: gigahertz < 3 ? 32 : 42
            case .smallCell: gigahertz < 7 ? 16 : 22
            }
        }
    }

    enum Place: String, CaseIterable, Identifiable, Sendable {
        case outdoors = "Outdoors", car = "In a car", indoors = "Indoors"
        var id: String { rawValue }
        /// Assumed mean loss from hand, body, car or walls, and its spread, dB.
        var loss: (mean: Double, spread: Double) {
            switch self {
            case .outdoors: (5, 4)
            case .car: (13, 5)
            case .indoors: (20, 8)
            }
        }
    }

    static let modelLimits = 10.0...5000.0
    static let powerSpread = 6.0

    static func estimate(rsrp: Double, gigahertz f: Double, site: Site, place: Place) -> DistanceRange {
        let loss = site.power(f) - rsrp - place.loss.mean
        func spread(_ shadow: Double) -> Double {
            1.28 * (shadow * shadow + powerSpread * powerSpread + place.loss.spread * place.loss.spread).squareRoot()
        }
        let near = invert(loss - spread(site == .tower ? 6 : 7.82)) { blocked($0, f, site) }
        let far = invert(loss + spread(4)) { clear($0, f, site) }
        return DistanceRange(near: near <= modelLimits.lowerBound ? 0 : near, far: far >= modelLimits.upperBound ? nil : far)
    }

    /// Line-of-sight path loss in dB at a slant distance in metres, phone at 1.5 m.
    static func clear(_ d: Double, _ f: Double, _ site: Site) -> Double {
        let h = site.height, breakpoint = 4 * (h - 1) * 0.5 * f * 1e9 / 299_792_458
        let ground = max(0, d * d - (h - 1.5) * (h - 1.5)).squareRoot()
        let (base, slope, correction) = site == .tower ? (28.0, 22.0, 9.0) : (32.4, 21.0, 9.5)
        if ground <= breakpoint { return base + slope * log10(d) + 20 * log10(f) }
        return base + 40 * log10(d) + 20 * log10(f) - correction * log10(breakpoint * breakpoint + (h - 1.5) * (h - 1.5))
    }

    /// Obstructed path loss, never less than the clear path.
    static func blocked(_ d: Double, _ f: Double, _ site: Site) -> Double {
        let raw = site == .tower ? 13.54 + 39.08 * log10(d) + 20 * log10(f) : 22.4 + 35.3 * log10(d) + 21.3 * log10(f)
        return max(clear(d, f, site), raw)
    }

    private static func invert(_ loss: Double, _ model: (Double) -> Double) -> Double {
        var lo = modelLimits.lowerBound, hi = modelLimits.upperBound
        if model(lo) >= loss { return lo }
        if model(hi) <= loss { return hi }
        for _ in 0..<60 {
            let mid = (lo * hi).squareRoot()
            if model(mid) < loss { lo = mid } else { hi = mid }
        }
        return lo
    }
}

/// Timing advance is a real time-of-flight measurement made by the network, so it beats signal strength.
/// Reflections lengthen the path, so the tower may be closer than this but is rarely farther.
enum TimingAdvance {
    /// One step is 16 × 64 / 2^µ basic time units there and back: about 78 m for LTE.
    static func step(numerology: Int) -> Double { 299_792_458 * 16 / 30_720_000 / 2 / Double(1 << numerology) }

    static func range(_ value: Int, numerology: Int) -> DistanceRange {
        let s = step(numerology: numerology)
        return DistanceRange(near: Double(max(0, value - 1)) * s, far: Double(value + 1) * s)
    }
}

/// Bluetooth distance from received strength, using the log-distance model.
struct BluetoothDistance: Hashable, Sendable {
    enum Surroundings: String, CaseIterable, Identifiable, Sendable {
        case open = "Open", room = "Room", cluttered = "Cluttered"
        var id: String { rawValue }
        var exponent: Double { switch self { case .open: 2.0; case .room: 2.5; case .cluttered: 3.2 } }
    }

    static let typicalAtOneMetre = -59.0

    /// Strength expected at one metre, dBm.
    var atOneMetre = typicalAtOneMetre
    var isCalibrated = false
    var surroundings = Surroundings.room

    /// Reference strength from an advertised transmit power: free space loses about 40 dB in the first metre at 2.44 GHz.
    static func reference(txPower: Double) -> Double { txPower - 40 }

    func distance(rssi: Double) -> Double { pow(10, (atOneMetre - rssi) / (10 * surroundings.exponent)) }

    /// Averaging cannot remove the effect of bodies, reflections and orientation, so the spread stays wide.
    func range(rssi: Double) -> DistanceRange {
        let spread = pow(10, 1.28 * (isCalibrated ? 5.0 : 8.0) / (10 * surroundings.exponent)), d = distance(rssi: rssi)
        return DistanceRange(near: d / spread, far: d * spread)
    }
}

/// Median of the last few readings. It ignores single dropouts, which are common because
/// each packet may arrive on a different advertising channel.
struct SignalSmoother: Hashable, Sendable {
    private var values: [Double] = []
    let size: Int
    init(size: Int = 15) { self.size = size }

    mutating func add(_ v: Double) {
        values.append(v)
        if values.count > size { values.removeFirst() }
    }

    var count: Int { values.count }
    var value: Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted(), m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }
}
