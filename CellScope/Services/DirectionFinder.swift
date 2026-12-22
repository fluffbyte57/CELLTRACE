import ARKit
import AVFoundation
import Foundation
import Observation
import UIKit

/// Combines a Bluetooth device's signal with how the phone moves, to point towards the device.
/// ARKit uses the camera only to track movement. No picture is shown, kept or sent.
@MainActor
@Observable
final class DirectionFinder {
    enum Phase { case starting, running, cameraDenied, unsupported }

    private(set) var phase = Phase.starting
    private(set) var estimate: DirectionLocator.Estimate?
    /// Degrees for the arrow. It accumulates, so the arrow never spins the long way round.
    private(set) var arrow = 0.0
    private(set) var turnCoverage = 0.0
    private(set) var walked = 0.0
    private(set) var sideways = 0.0
    private(set) var rssi: Double?
    private(set) var isTracking = false
    private(set) var isHearing = false

    @ObservationIgnored let ranger = BluetoothRanger()
    @ObservationIgnored private let session = ARSession()
    @ObservationIgnored private var locator: DirectionLocator?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var fresh: [Double] = []
    @ObservationIgnored private var lastHeard = Date.distantPast
    @ObservationIgnored private var lastSample = (time: Date.distantPast, pose: DirectionLocator.Pose(x: 0, y: 0, heading: 0))

    func start(_ device: BluetoothRanger.Device, surroundings: BluetoothDistance.Surroundings) {
        guard loop == nil else { return }
        #if DEBUG
        if DebugLaunch.value("page") == "find" { showExample(); return }
        #endif
        guard ARWorldTrackingConfiguration.isSupported else { phase = .unsupported; return }
        phase = .starting
        loop = Task { [weak self] in
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard let self, !Task.isCancelled else { return }
            guard allowed else { phase = .cameraDenied; loop = nil; return }
            locator = DirectionLocator(model: ranger.model(for: device, surroundings))
            estimate = nil
            fresh = []
            ranger.onSignal = { [weak self] id, rssi in
                guard let self, id == device.id else { return }
                fresh.append(rssi)
                lastHeard = .now
            }
            ranger.start()
            session.run(ARWorldTrackingConfiguration(), options: [.resetTracking, .removeExistingAnchors])
            UIApplication.shared.isIdleTimerDisabled = true
            phase = .running
            while !Task.isCancelled {
                step()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        session.pause()
        ranger.onSignal = nil
        ranger.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func step() {
        isHearing = lastHeard.timeIntervalSinceNow > -6
        guard let pose = currentPose() else { isTracking = false; fresh = []; return }
        isTracking = true
        let now = Date.now
        let moved = hypot(pose.x - lastSample.pose.x, pose.y - lastSample.pose.y)
        let turned = abs(remainder(pose.heading - lastSample.pose.heading, 2 * .pi))
        // Standing still adds little that is new, so those readings are taken less often.
        let wait = moved > 0.1 || turned > 0.14 ? 0.35 : 3
        if !fresh.isEmpty, now.timeIntervalSince(lastSample.time) >= wait {
            let value = fresh.sorted()[fresh.count / 2]
            fresh = []
            locator?.add(rssi: value, at: pose)
            lastSample = (now, pose)
            rssi = value
            turnCoverage = locator?.turnCoverage ?? 0
            walked = locator?.walked ?? 0
            sideways = locator?.sidewaysSpread ?? 0
        }
        estimate = locator?.estimate(from: pose)
        if let estimate { arrow += remainder(estimate.bearing * 180 / .pi - arrow, 360) }
    }

    /// Position on the floor and the way the user faces. ARKit's x axis runs from the top of the phone to
    /// the bottom and z points out of the screen, so adding "away from the screen" and "towards the top"
    /// works whether the phone is held upright or flat.
    private func currentPose() -> DirectionLocator.Pose? {
        guard let camera = session.currentFrame?.camera, case .normal = camera.trackingState else { return nil }
        let t = camera.transform
        let forward = -(t.columns.2 + t.columns.0)
        guard hypot(forward.x, forward.z) > 0.1 else { return nil }
        return .init(x: Double(t.columns.3.x), y: Double(-t.columns.3.z), heading: Double(atan2(forward.x, -forward.z)))
    }

    #if DEBUG
    /// Simulated readings of a device to the front right, so CI can show the screen without a radio or camera.
    private func showExample() {
        var l = DirectionLocator(model: BluetoothDistance())
        var path: [DirectionLocator.Pose] = []
        for i in 0..<36 { path.append(.init(x: 0, y: 0, heading: Double(i) * Double.pi / 18)) }
        for i in 1...10 { path.append(.init(x: 0, y: Double(i) * 0.3, heading: 0)) }
        for i in 1...10 { path.append(.init(x: Double(i) * -0.3, y: 3, heading: 0)) }
        for p in path {
            let dx: Double = 2 - p.x, dy: Double = 6 - p.y, d: Double = hypot(dx, dy)
            let facing: Double = (dx * sin(p.heading) + dy * cos(p.heading)) / d
            let level: Double = -59 - 25 * log10(d) - 4 * (1 - facing)
            rssi = level
            l.add(rssi: level, at: p)
        }
        locator = l
        (turnCoverage, walked, sideways, isTracking, isHearing) = (l.turnCoverage, l.walked, l.sidewaysSpread, true, true)
        estimate = l.estimate(from: path[path.count - 1])
        arrow = (estimate?.bearing ?? 0) * 180 / .pi
        phase = .running
    }
    #endif
}
