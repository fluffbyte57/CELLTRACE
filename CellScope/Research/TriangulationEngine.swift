import Foundation

/// Educational position solver.
///
/// Despite the conventional name, working from distances is *trilateration*. For towers `a_i` with
/// distance estimates `d_i` of standard deviation `σ_i`, it finds the position minimising
///
///     Σ ((‖p − a_i‖ − d_i) / σ_i)²
///
/// using Levenberg–Marquardt on a local east/north plane.
enum TriangulationEngine {
    struct Anchor: Hashable, Sendable {
        var position: GeoPoint
        var distance: Double
        var sigma: Double
    }

    struct Ellipse: Hashable, Sendable {
        var semiMajor: Double
        var semiMinor: Double
        /// Direction of the major axis, degrees clockwise from north.
        var bearing: Double
    }

    struct Solution: Sendable {
        var position: GeoPoint
        /// Predicted minus supplied distance for each anchor, metres.
        var residuals: [Double]
        var rmsResidual: Double
        /// Region containing the true position 95% of the time, if the stated σ values are honest.
        var ellipse95: Ellipse
        /// Horizontal dilution of precision: position error per unit of range error, from geometry alone.
        var hdop: Double
        /// Weighted squared residuals over degrees of freedom; well above 1 means the distances
        /// disagree by more than their stated σ allows.
        var reducedChiSquare: Double
        /// Another position that fits about as well, such as the mirror image across a line of towers.
        var alternative: GeoPoint?
        var iterations: Int
    }

    enum Failure: Error, Equatable, LocalizedError {
        case tooFewAnchors, invalidInput, duplicateAnchors, poorGeometry

        var errorDescription: String? {
            switch self {
            case .tooFewAnchors: "At least three towers with distances are needed. Two circles generally cross at two points."
            case .invalidInput: "Coordinates must be valid, distances zero or more, and uncertainties greater than zero."
            case .duplicateAnchors: "Fewer than three distinct tower positions. Towers at the same site add no geometric information."
            case .poorGeometry: "The solution lies in line with every tower, so position across that line is not constrained. Add a tower off to one side."
            }
        }
    }

    static func solve(_ anchors: [Anchor]) throws -> Solution {
        guard anchors.count >= 3 else { throw Failure.tooFewAnchors }
        guard anchors.allSatisfy({ $0.position.isValid && $0.distance.isFinite && $0.distance >= 0 && $0.sigma.isFinite && $0.sigma > 0 })
        else { throw Failure.invalidInput }

        // The first tower anchors the frame, so sites either side of the date line still work.
        let frame = LocalFrame(origin: anchors[0].position)
        let pts = anchors.map { frame.toLocal($0.position) }
        var distinct: [(x: Double, y: Double)] = []
        for p in pts where !distinct.contains(where: { hypot($0.x - p.x, $0.y - p.y) < 1 }) { distinct.append(p) }
        guard distinct.count >= 3 else { throw Failure.duplicateAnchors }

        let cx = pts.map(\.x).reduce(0, +) / Double(pts.count)
        let cy = pts.map(\.y).reduce(0, +) / Double(pts.count)
        let spread = max(pts.map { hypot($0.x - cx, $0.y - cy) }.max() ?? 1, 1)
        let reach = max(spread, anchors.map(\.distance).max() ?? 1)

        // The cost surface can have more than one minimum, so start from several places and keep the best.
        var starts = [(x: cx, y: cy)]
        if let linear = linearEstimate(pts, anchors) { starts.append(linear) }
        for k in 0..<8 {
            let a = Double(k) * .pi / 4
            starts.append((cx + reach * cos(a), cy + reach * sin(a)))
        }
        let fits = starts.map { descend(from: $0, pts, anchors) }.sorted { $0.cost < $1.cost }
        let best = fits[0]

        // Fisher information JᵀWJ, and the unweighted JᵀJ for HDOP.
        var info = Sym2(), geom = Sym2()
        var residuals: [Double] = []
        for (p, a) in zip(pts, anchors) {
            let dx = best.x - p.x, dy = best.y - p.y, r = hypot(dx, dy)
            residuals.append(r - a.distance)
            guard r > 1e-6 else { continue }
            info.add(dx / r, dy / r, weight: 1 / (a.sigma * a.sigma))
            geom.add(dx / r, dy / r, weight: 1)
        }
        guard let cov = info.inverse, let dop = geom.inverse, (dop.a + dop.c).squareRoot() < 100 else { throw Failure.poorGeometry }

        // 95% point of chi-square with 2 degrees of freedom is 5.991.
        let e = cov.eigen, k95 = 5.991.squareRoot()
        var bearing = 90 - e.angle * 180 / .pi
        bearing = bearing.truncatingRemainder(dividingBy: 180)
        if bearing < 0 { bearing += 180 }

        let dof = Double(max(anchors.count - 2, 1))
        let alternative = fits.first {
            hypot($0.x - best.x, $0.y - best.y) > max(5 * e.major.squareRoot(), 1) && $0.cost < best.cost + 5.991
        }
        return Solution(
            position: frame.toGeo(x: best.x, y: best.y),
            residuals: residuals,
            rmsResidual: (residuals.map { $0 * $0 }.reduce(0, +) / Double(residuals.count)).squareRoot(),
            ellipse95: Ellipse(semiMajor: k95 * e.major.squareRoot(), semiMinor: k95 * e.minor.squareRoot(), bearing: bearing),
            hdop: (dop.a + dop.c).squareRoot(),
            reducedChiSquare: best.cost / dof,
            alternative: alternative.map { frame.toGeo(x: $0.x, y: $0.y) },
            iterations: best.iterations
        )
    }

    static func ellipsePoints(center: GeoPoint, _ e: Ellipse, count: Int = 72) -> [GeoPoint] {
        let frame = LocalFrame(origin: center)
        let b = e.bearing * .pi / 180
        return (0..<count).map { i in
            let t = 2 * .pi * Double(i) / Double(count)
            let u = e.semiMajor * cos(t), v = e.semiMinor * sin(t)
            return frame.toGeo(x: u * sin(b) + v * cos(b), y: u * cos(b) - v * sin(b))
        }
    }

    // MARK: - Internals

    private struct Fit { var x: Double, y: Double, cost: Double, iterations: Int }

    /// Symmetric 2×2 matrix [[a, b], [b, c]].
    private struct Sym2 {
        var a = 0.0, b = 0.0, c = 0.0

        mutating func add(_ x: Double, _ y: Double, weight w: Double) {
            a += w * x * x; b += w * x * y; c += w * y * y
        }

        var inverse: Sym2? {
            let det = a * c - b * b
            guard det > 1e-12 * max(a * a, c * c), det.isFinite else { return nil }
            return Sym2(a: c / det, b: -b / det, c: a / det)
        }

        var eigen: (major: Double, minor: Double, angle: Double) {
            let mean = (a + c) / 2, d = hypot((a - c) / 2, b)
            return (mean + d, max(mean - d, 0), 0.5 * atan2(2 * b, a - c))
        }
    }

    /// Subtracting the first circle equation from the others removes the squared unknowns.
    private static func linearEstimate(_ pts: [(x: Double, y: Double)], _ anchors: [Anchor]) -> (x: Double, y: Double)? {
        var m = Sym2(), rx = 0.0, ry = 0.0
        let p0 = pts[0], d0 = anchors[0].distance
        for i in 1..<pts.count {
            let ax = 2 * (pts[i].x - p0.x), ay = 2 * (pts[i].y - p0.y)
            let b = d0 * d0 - anchors[i].distance * anchors[i].distance
                + pts[i].x * pts[i].x - p0.x * p0.x + pts[i].y * pts[i].y - p0.y * p0.y
            m.add(ax, ay, weight: 1); rx += ax * b; ry += ay * b
        }
        guard let inv = m.inverse else { return nil }
        return (inv.a * rx + inv.b * ry, inv.b * rx + inv.c * ry)
    }

    private static func descend(from start: (x: Double, y: Double), _ pts: [(x: Double, y: Double)], _ anchors: [Anchor]) -> Fit {
        func cost(_ x: Double, _ y: Double) -> Double {
            zip(pts, anchors).reduce(0) { sum, e in
                let r = (hypot(x - e.0.x, y - e.0.y) - e.1.distance) / e.1.sigma
                return sum + r * r
            }
        }
        var x = start.x, y = start.y, current = cost(x, y), lambda = 1e-3, n = 0
        while n < 200 {
            n += 1
            var h = Sym2(), gx = 0.0, gy = 0.0
            for (p, a) in zip(pts, anchors) {
                let dx = x - p.x, dy = y - p.y, r = max(hypot(dx, dy), 1e-6), w = 1 / (a.sigma * a.sigma)
                h.add(dx / r, dy / r, weight: w)
                gx += w * (r - a.distance) * dx / r
                gy += w * (r - a.distance) * dy / r
            }
            let trace = h.a + h.c
            h.a += lambda * trace; h.c += lambda * trace
            guard let inv = h.inverse else { lambda *= 10; if lambda > 1e12 { break }; continue }
            let sx = -(inv.a * gx + inv.b * gy), sy = -(inv.b * gx + inv.c * gy)
            let next = cost(x + sx, y + sy)
            if next <= current {
                x += sx; y += sy; current = next
                lambda = max(lambda / 10, 1e-12)
                if hypot(sx, sy) < 1e-4 { break }
            } else {
                lambda *= 10
                if lambda > 1e12 { break }
            }
        }
        return Fit(x: x, y: y, cost: current, iterations: n)
    }
}

// MARK: - Simulation

/// Generates clearly labelled synthetic distances around a receiver the user places by hand.
/// Never seeded from GPS or cellular metadata.
enum RangeSimulator {
    /// Real networks quantise range through timing advance; one step is c · T / 2.
    enum Quantisation: String, CaseIterable, Identifiable, Sendable {
        case none, nr30, lte, gsm
        var id: String { rawValue }

        var stepMetres: Double? {
            switch self {
            case .none: nil
            case .nr30: 39.0   // 16·64·Tc / 2, µ = 1
            case .lte: 78.1    // 16·Ts
            case .gsm: 553.5   // one 48/13 µs bit period
            }
        }

        var title: String {
            switch self {
            case .none: "None"
            case .nr30: "5G NR 30 kHz (39 m)"
            case .lte: "LTE (78 m)"
            case .gsm: "GSM (554 m)"
            }
        }
    }

    static func distances(from receiver: GeoPoint, to towers: [GeoPoint], noiseSigma: Double,
                          quantisation: Quantisation, seed: UInt64) -> [Double] {
        var rng = SplitMix64(state: seed)
        // Same plane as the solver, so zero noise gives zero residual.
        let frame = LocalFrame(origin: towers.first ?? receiver)
        let r = frame.toLocal(receiver)
        return towers.map { t in
            let p = frame.toLocal(t)
            var d = max(0, hypot(r.x - p.x, r.y - p.y) + noiseSigma * rng.gaussian())
            if let step = quantisation.stepMetres { d = (d / step).rounded() * step }
            return d
        }
    }

    /// Standard deviation to declare: noise combined with uniform rounding error (step / √12).
    static func effectiveSigma(noiseSigma: Double, quantisation: Quantisation) -> Double {
        let q = (quantisation.stepMetres ?? 0) / 12.0.squareRoot()
        return max((noiseSigma * noiseSigma + q * q).squareRoot(), 1)
    }
}

struct SplitMix64: RandomNumberGenerator, Sendable {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func gaussian() -> Double {
        let u = Double.random(in: Double.leastNonzeroMagnitude..<1, using: &self)
        let v = Double.random(in: 0..<1, using: &self)
        return (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
    }
}
