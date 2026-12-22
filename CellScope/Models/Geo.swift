import Foundation

/// A WGS-84 position in degrees. Kept free of CoreLocation so the core builds anywhere.
struct GeoPoint: Codable, Hashable, Sendable {
    var latitude: Double
    var longitude: Double

    var isValid: Bool {
        latitude.isFinite && longitude.isFinite && abs(latitude) <= 90 && abs(longitude) <= 180
    }

    /// Great-circle distance in metres (haversine, mean Earth radius).
    func distance(to other: GeoPoint) -> Double {
        let r = 6_371_008.8
        let p1 = latitude * .pi / 180, p2 = other.latitude * .pi / 180
        let dp = p2 - p1, dl = (other.longitude - longitude) * .pi / 180
        let h = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }

    /// Which way `other` lies, as one of eight compass directions.
    func compass(to other: GeoPoint) -> String {
        let v = LocalFrame(origin: self).toLocal(other), names = ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"]
        return names[(Int((atan2(v.x, v.y) / (.pi / 4)).rounded()) + 8) % 8]
    }
}

/// Local east/north tangent-plane approximation using the WGS-84 radii of curvature at `origin`.
/// Good to a few metres over tens of kilometres, far below any cellular ranging error.
struct LocalFrame: Sendable {
    let origin: GeoPoint
    private let metresPerDegreeLat: Double
    private let metresPerDegreeLon: Double

    init(origin: GeoPoint) {
        self.origin = origin
        let a = 6_378_137.0, e2 = 0.00669437999014
        let phi = origin.latitude * .pi / 180
        let w = 1 - e2 * sin(phi) * sin(phi)
        metresPerDegreeLat = a * (1 - e2) / pow(w, 1.5) * .pi / 180
        metresPerDegreeLon = max(a / sqrt(w) * cos(phi) * .pi / 180, 1e-6)
    }

    func toLocal(_ p: GeoPoint) -> (x: Double, y: Double) {
        var dLon = p.longitude - origin.longitude
        if dLon > 180 { dLon -= 360 } else if dLon < -180 { dLon += 360 }
        return (dLon * metresPerDegreeLon, (p.latitude - origin.latitude) * metresPerDegreeLat)
    }

    func toGeo(x: Double, y: Double) -> GeoPoint {
        var lon = origin.longitude + x / metresPerDegreeLon
        if lon > 180 { lon -= 360 } else if lon < -180 { lon += 360 }
        return GeoPoint(latitude: origin.latitude + y / metresPerDegreeLat, longitude: lon)
    }
}

enum CoordinateFormat {
    /// Decimal places justified by the fix accuracy: no false precision.
    static func decimals(forAccuracy metres: Double?) -> Int {
        guard let metres, metres > 0 else { return 5 }
        return min(6, max(2, Int((-log10(metres / 111_320)).rounded(.up))))
    }

    static func string(_ p: GeoPoint, accuracy: Double?) -> String {
        "\(latitude(p.latitude, accuracy: accuracy))  \(longitude(p.longitude, accuracy: accuracy))"
    }

    static func latitude(_ v: Double, accuracy: Double?) -> String {
        String(format: "%.\(decimals(forAccuracy: accuracy))f°", abs(v)) + (v < 0 ? " S" : " N")
    }

    static func longitude(_ v: Double, accuracy: Double?) -> String {
        String(format: "%.\(decimals(forAccuracy: accuracy))f°", abs(v)) + (v < 0 ? " W" : " E")
    }
}
