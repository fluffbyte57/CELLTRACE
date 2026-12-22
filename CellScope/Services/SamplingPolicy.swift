import Foundation

/// Decides when a location fix or timer tick deserves a stored observation.
/// Network changes bypass this and are always recorded immediately.
struct SamplingPolicy: Codable, Hashable, Sendable {
    /// Metres moved before a new observation.
    var minimumDistance: Double = 25
    /// Seconds between movement observations, however fast the phone moves.
    var minimumInterval: TimeInterval = 5
    /// Seconds without any observation before one is written anyway.
    var heartbeat: TimeInterval = 60

    struct Last: Sendable {
        var time: Date
        var point: GeoPoint?
    }

    func shouldRecordMovement(to point: GeoPoint, accuracy: Double, at now: Date, last: Last?) -> Bool {
        guard let last else { return true }
        guard now.timeIntervalSince(last.time) >= minimumInterval else { return false }
        guard let previous = last.point else { return true }
        // Movement smaller than the fix's own uncertainty is jitter, not movement.
        return previous.distance(to: point) >= max(minimumDistance, accuracy)
    }

    func shouldRecordHeartbeat(at now: Date, last: Last?) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last.time) >= heartbeat - 1
    }
}
