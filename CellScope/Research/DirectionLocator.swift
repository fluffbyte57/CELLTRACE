import Foundation

/// Works out where a stationary Bluetooth device is from how its signal changes as you turn and walk.
///
/// A map of possible positions around the starting point is scored against every reading. Distance
/// changes the strength as you walk, and your body weakens signals from behind as you turn. The
/// approach follows published work that combined beacon strength with phone motion (LocBLE, 2017).
struct DirectionLocator: Sendable {
    /// Metres from the start. Any fixed axes will do, as long as the heading uses the same ones.
    struct Pose: Hashable, Sendable {
        var x: Double
        var y: Double
        /// Radians, clockwise from +y: where the user faces.
        var heading: Double
    }

    struct Estimate: Hashable, Sendable {
        /// Radians clockwise from where the user faces, -π to π.
        var bearing: Double
        /// Circular standard deviation in radians. Small means the direction is well settled.
        var spread: Double
        var distance: Double
        var near: Double
        var far: Double

        enum Quality: Sendable { case searching, rough, good }
        var quality: Quality { spread < 0.45 ? .good : spread < 0.95 ? .rough : .searching }
    }

    private struct Unknown: Sendable { var offset: Double, body: Double, penalty: Double }

    static let cell = 0.75, half = 24
    private static let side = 2 * half + 1
    private static let sigma = 6.0

    private let atOneMetre: Double
    private let exponent: Double
    private let unknowns: [Unknown]
    private var score: [Double]
    private var probability: [Double]
    private var prior: [Double] = []
    private(set) var samples = 0
    private var headingBins = Set<Int>()
    private var last: Pose?
    /// Metres walked between readings.
    private(set) var walked = 0.0
    /// How far the walk has spread sideways as well as forwards. Walking in one straight line leaves a mirror image.
    private var moments = (n: 0.0, x: 0.0, y: 0.0, xx: 0.0, yy: 0.0, xy: 0.0)

    init(model: BluetoothDistance) {
        atOneMetre = model.atOneMetre
        exponent = model.surroundings.exponent
        // The device's real strength and the user's body are unknown, so several values are tried at once.
        let offsets = model.isCalibrated ? [-4.0, 0, 4] : [-14.0, -7, 0, 7, 14]
        let width = model.isCalibrated ? 4.0 : 9.0
        unknowns = offsets.flatMap { o in [4.0, 12.0].map { Unknown(offset: o, body: $0, penalty: -o * o / (2 * width * width)) } }
        score = Array(repeating: 0, count: Self.side * Self.side * unknowns.count)
        for i in score.indices {
            let c = i / unknowns.count, x = Double(c % Self.side - Self.half) * Self.cell, y = Double(c / Self.side - Self.half) * Self.cell
            prior.append(unknowns[i % unknowns.count].penalty - log(max(1, (x * x + y * y).squareRoot())))
        }
        probability = Array(repeating: 1 / Double(Self.side * Self.side), count: Self.side * Self.side)
    }

    /// Share of a full turn covered so far.
    var turnCoverage: Double { Double(headingBins.count) / 12 }

    /// Standard deviation of the walk across its narrowest direction, in metres.
    var sidewaysSpread: Double {
        guard moments.n > 1 else { return 0 }
        let a = moments.xx / moments.n - pow(moments.x / moments.n, 2), c = moments.yy / moments.n - pow(moments.y / moments.n, 2)
        let b = moments.xy / moments.n - moments.x * moments.y / (moments.n * moments.n)
        return max(0, (a + c) / 2 - (pow((a - c) / 2, 2) + b * b).squareRoot()).squareRoot()
    }

    /// Adds a smoothed reading taken at `pose`.
    mutating func add(rssi: Double, at pose: Pose) {
        samples += 1
        let turn = 2 * Double.pi
        headingBins.insert(Int((pose.heading / turn - (pose.heading / turn).rounded(.down)) * 12) % 12)
        if let last { walked += hypot(pose.x - last.x, pose.y - last.y) }
        last = pose
        moments = (moments.n + 1, moments.x + pose.x, moments.y + pose.y, moments.xx + pose.x * pose.x, moments.yy + pose.y * pose.y, moments.xy + pose.x * pose.y)

        let fx = sin(pose.heading), fy = cos(pose.heading), count = unknowns.count
        var i = 0
        score.withUnsafeMutableBufferPointer { s in
            for row in -Self.half...Self.half {
                for column in -Self.half...Self.half {
                    let dx = Double(column) * Self.cell - pose.x, dy = Double(row) * Self.cell - pose.y
                    let d = max(0.5, (dx * dx + dy * dy).squareRoot())
                    let loss = 10 * exponent * log10(d), behind = (1 - (dx * fx + dy * fy) / d) / 2
                    for k in 0..<count {
                        let r = (rssi - (atOneMetre + unknowns[k].offset - loss - unknowns[k].body * behind)) / Self.sigma
                        let q = r * r / 2
                        // Large misses are capped, so one odd reading cannot decide the result. Older evidence
                        // fades slowly, and each reading counts for part, because neighbours share reflections.
                        s[i] = s[i] * 0.995 - 0.6 * q / (1 + q / 5)
                        i += 1
                    }
                }
            }
        }
        refresh()
    }

    func estimate(from pose: Pose) -> Estimate? {
        guard samples >= 4 else { return nil }
        var sx = 0.0, sy = 0.0, distances: [(d: Double, p: Double)] = []
        distances.reserveCapacity(probability.count)
        for (i, p) in probability.enumerated() where p > 1e-7 {
            let dx = Double(i % Self.side - Self.half) * Self.cell - pose.x, dy = Double(i / Self.side - Self.half) * Self.cell - pose.y
            let d = max(0.01, (dx * dx + dy * dy).squareRoot())
            sx += p * dx / d
            sy += p * dy / d
            distances.append((d, p))
        }
        let length = min(1, max(1e-9, hypot(sx, sy)))
        distances.sort { $0.d < $1.d }
        let total = distances.reduce(0) { $0 + $1.p }
        func quantile(_ q: Double) -> Double {
            var sum = 0.0
            for e in distances { sum += e.p; if sum >= q * total { return e.d } }
            return distances.last?.d ?? 0
        }
        return Estimate(bearing: remainder(atan2(sx, sy) - pose.heading, 2 * .pi), spread: (-2 * log(length)).squareRoot(),
                        distance: quantile(0.5), near: quantile(0.1), far: quantile(0.9))
    }

    private mutating func refresh() {
        let count = unknowns.count
        var top = -Double.infinity
        for i in score.indices { top = max(top, score[i] + prior[i]) }
        var total = 0.0
        for c in probability.indices {
            var p = 0.0
            for k in 0..<count { p += exp(score[c * count + k] + prior[c * count + k] - top) }
            probability[c] = p
            total += p
        }
        for c in probability.indices { probability[c] /= total }
    }
}
