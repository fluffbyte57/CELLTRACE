import CoreLocation
import Foundation
import Observation

struct LocationFix: Hashable, Sendable {
    var point: GeoPoint
    var horizontalAccuracy: Double
    var altitude: Double?
    var verticalAccuracy: Double?
    var speed: Double?
    var course: Double?
    var timestamp: Date
    var isSimulated: Bool

    /// nil when Core Location marks the coordinate invalid. Negative fields mean "unknown", so they become nil.
    init?(_ l: CLLocation) {
        guard l.horizontalAccuracy >= 0, CLLocationCoordinate2DIsValid(l.coordinate) else { return nil }
        point = GeoPoint(latitude: l.coordinate.latitude, longitude: l.coordinate.longitude)
        horizontalAccuracy = l.horizontalAccuracy
        altitude = l.verticalAccuracy > 0 ? l.altitude : nil
        verticalAccuracy = l.verticalAccuracy > 0 ? l.verticalAccuracy : nil
        speed = l.speed >= 0 ? l.speed : nil
        course = l.course >= 0 ? l.course : nil
        timestamp = l.timestamp
        isSimulated = l.sourceInformation?.isSimulatedBySoftware ?? false
    }
}

/// Runs GPS only while a screen shows it or a recording needs it.
@MainActor
@Observable
final class LocationMonitor: NSObject {
    private(set) var authorization: CLAuthorizationStatus
    private(set) var isPrecise: Bool
    private(set) var fix: LocationFix?
    /// Compass heading in degrees true, when calibrated. Separate from course over ground.
    private(set) var heading: Double?
    private(set) var isRunning = false
    private(set) var lastError: String?

    @ObservationIgnored var onFix: ((LocationFix) -> Void)?
    @ObservationIgnored private let manager: CLLocationManager

    /// A visible screen needs live position.
    var isDisplayed = false { didSet { if isDisplayed != oldValue { apply() } } }
    /// Another screen, such as Identify my tower, needs live position.
    var isNeeded = false { didSet { if isNeeded != oldValue { apply() } } }
    var isRecording = false { didSet { if isRecording != oldValue { apply() } } }
    /// User opt-in: keep a running recording alive while the screen is locked.
    var allowsBackground = false { didSet { if allowsBackground != oldValue { apply() } } }

    override init() {
        let manager = CLLocationManager()
        self.manager = manager
        authorization = manager.authorizationStatus
        isPrecise = manager.accuracyAuthorization == .fullAccuracy
        super.init()
        manager.delegate = self
        manager.activityType = .other
        manager.headingFilter = 5
    }

    /// The latest fix, unless it is too old to say where the phone is now.
    var recentFix: LocationFix? { fix.flatMap { $0.timestamp.timeIntervalSinceNow > -60 ? $0 : nil } }

    var isAuthorized: Bool { authorization == .authorizedWhenInUse || authorization == .authorizedAlways }

    var statusTitle: String {
        switch authorization {
        case .notDetermined: "Not requested"
        case .denied: "Denied"
        case .restricted: "Restricted on this device"
        case .authorizedWhenInUse: isPrecise ? "While using, precise" : "While using, approximate"
        case .authorizedAlways: isPrecise ? "Always, precise" : "Always, approximate"
        @unknown default: "Unknown"
        }
    }

    func requestAccess() { manager.requestWhenInUseAuthorization() }

    func requestPrecise() {
        manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "Survey") { _ in }
    }

    private func apply() {
        let isShown = isDisplayed || isNeeded
        guard isAuthorized, isShown || isRecording else {
            manager.stopUpdatingLocation()
            manager.stopUpdatingHeading()
            isRunning = false
            return
        }
        manager.desiredAccuracy = isRecording ? kCLLocationAccuracyBest : kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = isRecording ? 5 : kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = !isRecording
        // Setting this without the background mode in Info.plist raises an exception, so check first.
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        manager.allowsBackgroundLocationUpdates = isRecording && allowsBackground && modes.contains("location")
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        if isShown, CLLocationManager.headingAvailable() { manager.startUpdatingHeading() } else { manager.stopUpdatingHeading() }
        isRunning = true
    }

    private func authorizationChanged() {
        authorization = manager.authorizationStatus
        isPrecise = manager.accuracyAuthorization == .fullAccuracy
        if !isAuthorized { fix = nil; heading = nil }
        apply()
    }
}

// The manager is created on the main thread, so Core Location calls these on the main thread.
extension LocationMonitor: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated { authorizationChanged() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let fixes = locations.compactMap(LocationFix.init)
        MainActor.assumeIsolated {
            for f in fixes {
                fix = f
                lastError = nil
                // Ignore cached fixes delivered at start-up.
                if abs(f.timestamp.timeIntervalSinceNow) < 15 { onFix?(f) }
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let value = newHeading.headingAccuracy >= 0 && newHeading.trueHeading >= 0 ? newHeading.trueHeading : nil
        MainActor.assumeIsolated { heading = value }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let code = (error as? CLError)?.code
        MainActor.assumeIsolated {
            // locationUnknown is transient; Core Location keeps trying.
            if code != .locationUnknown { lastError = error.localizedDescription }
        }
    }
}
