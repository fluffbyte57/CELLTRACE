import Foundation
import MultipeerConnectivity
import NearbyInteraction
import Observation
import simd

/// Measures the distance to another iPhone running CellScope with Ultra Wideband time of flight.
///
/// The two phones find each other directly over local wireless, with no server. Measuring starts only
/// after someone taps the other phone here and its owner accepts there. Nothing is saved.
@MainActor
@Observable
final class PhoneRanger: NSObject {
    enum Phase: Equatable { case stopped, searching, waiting, measuring }

    struct Reading: Equatable {
        var distance: Double
        /// Degrees right of where the back of the phone points. nil when this iPhone cannot tell.
        var bearing: Double?
        var time = Date.now
    }

    private(set) var phase = Phase.stopped
    private(set) var peers: [MCPeerID] = []
    private(set) var partner: String?
    /// Name of a phone asking to connect.
    private(set) var request: String?
    private(set) var reading: Reading?
    private(set) var message: String?

    /// Apps are told only "iPhone" as the phone's name, so a short code tells two phones apart.
    let name = "iPhone " + String((0..<4).map { _ in "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".randomElement() ?? "A" })
    static var isSupported: Bool { NISession.deviceCapabilities.supportsPreciseDistanceMeasurement }

    @ObservationIgnored private static let service = "cellscope-uwb"
    @ObservationIgnored private lazy var me = MCPeerID(displayName: name)
    @ObservationIgnored private var link: MCSession?
    @ObservationIgnored private var advertiser: MCNearbyServiceAdvertiser?
    @ObservationIgnored private var browser: MCNearbyServiceBrowser?
    @ObservationIgnored private var answer: ((Bool, MCSession?) -> Void)?
    @ObservationIgnored private var ranging: NISession?
    @ObservationIgnored private var peerToken: NIDiscoveryToken?
    @ObservationIgnored private var patience: Task<Void, Never>?

    func start() {
        guard phase == .stopped, Self.isSupported else { return }
        let link = MCSession(peer: me, securityIdentity: nil, encryptionPreference: .required)
        link.delegate = self
        self.link = link
        let advertiser = MCNearbyServiceAdvertiser(peer: me, discoveryInfo: nil, serviceType: Self.service)
        advertiser.delegate = self
        advertiser.startAdvertisingPeer()
        self.advertiser = advertiser
        let browser = MCNearbyServiceBrowser(peer: me, serviceType: Self.service)
        browser.delegate = self
        browser.startBrowsingForPeers()
        self.browser = browser
        phase = .searching
    }

    func stop() {
        patience?.cancel()
        respond(accept: false)
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        link?.delegate = nil
        link?.disconnect()
        (advertiser, browser, link) = (nil, nil, nil)
        endRanging()
        peers = []
        partner = nil
        message = nil
        phase = .stopped
    }

    func connect(to peer: MCPeerID) {
        guard phase == .searching, let link else { return }
        message = nil
        partner = peer.displayName
        wait()
        browser?.invitePeer(peer, to: link, withContext: nil, timeout: 30)
    }

    func respond(accept: Bool) {
        guard let answer else { return }
        self.answer = nil
        if accept { partner = request; message = nil; wait() }
        request = nil
        answer(accept, accept ? link : nil)
    }

    /// The other phone may have left, in which case no callback ever comes.
    private func wait() {
        phase = .waiting
        patience?.cancel()
        patience = Task { [weak self] in
            try? await Task.sleep(for: .seconds(35))
            if !Task.isCancelled, self?.phase == .waiting { self?.fail("The other iPhone did not answer.") }
        }
    }

    func disconnect() {
        stop()
        start()
    }

    // MARK: - Ultra Wideband

    /// Each phone sends its temporary token to the other, then both measure.
    private func beginRanging() {
        let session = NISession()
        session.delegateQueue = .main
        session.delegate = self
        ranging = session
        guard let link, let token = session.discoveryToken,
              let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true) else {
            return fail("Ultra Wideband could not start.")
        }
        do { try link.send(data, toPeers: link.connectedPeers, with: .reliable) } catch { return fail("The other iPhone could not be reached.") }
        measure()
    }

    private func measure() {
        guard let ranging, let peerToken else { return }
        let c = NINearbyPeerConfiguration(peerToken: peerToken)
        c.isExtendedDistanceMeasurementEnabled = NISession.deviceCapabilities.supportsExtendedDistanceMeasurement
            && peerToken.deviceCapabilities.supportsExtendedDistanceMeasurement
        ranging.run(c)
        phase = .measuring
    }

    private func endRanging() {
        ranging?.delegate = nil
        ranging?.invalidate()
        ranging = nil
        peerToken = nil
        reading = nil
    }

    /// Back to searching, with an explanation.
    private func fail(_ text: String) {
        disconnect()
        message = text
    }

    private func linkChanged(_ session: MCSession, _ state: MCSessionState) {
        guard session === link else { return }
        switch state {
        case .connected where ranging == nil: beginRanging()
        case .notConnected where phase != .searching:
            fail(phase == .measuring ? "The other iPhone disconnected." : "The other iPhone did not accept, or the connection failed.")
        default: break
        }
    }

    private func received(_ data: Data, on session: MCSession) {
        guard session === link, let token = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NIDiscoveryToken.self, from: data) else { return }
        peerToken = token
        // The token may arrive before this phone has noticed the connection.
        if ranging == nil { beginRanging() } else { measure() }
    }
}

extension PhoneRanger: NISessionDelegate {
    nonisolated func session(_ session: NISession, didUpdate nearbyObjects: [NINearbyObject]) {
        guard let o = nearbyObjects.first else { return }
        let distance = o.distance.map(Double.init)
        let bearing = o.direction.map { Double(atan2($0.x, -$0.z)) * 180 / .pi }
        MainActor.assumeIsolated {
            guard session === ranging, let distance, distance >= 0 else { return }
            reading = Reading(distance: distance, bearing: bearing)
        }
    }

    nonisolated func session(_ session: NISession, didRemove nearbyObjects: [NINearbyObject], reason: NINearbyObject.RemovalReason) {
        MainActor.assumeIsolated {
            guard session === ranging else { return }
            reading = nil
            // Out of range or blocked: keep trying. The other reason means the other phone stopped.
            if reason == .timeout { measure() } else { fail("The other iPhone stopped measuring.") }
        }
    }

    nonisolated func sessionWasSuspended(_ session: NISession) {
        MainActor.assumeIsolated { if session === ranging { reading = nil } }
    }

    nonisolated func sessionSuspensionEnded(_ session: NISession) {
        MainActor.assumeIsolated { if session === ranging { measure() } }
    }

    nonisolated func session(_ session: NISession, didInvalidateWith error: Error) {
        let refused = (error as? NIError)?.code == .userDidNotAllow
        MainActor.assumeIsolated {
            guard session === ranging else { return }
            fail(refused ? "Nearby Interactions is not allowed. Turn it on in Settings > Apps > CellScope." : "Measuring stopped: \(error.localizedDescription)")
        }
    }
}

// Multipeer Connectivity calls these on its own queues.
extension PhoneRanger: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in self.linkChanged(session, state) }
    }
    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        Task { @MainActor in self.received(data, on: session) }
    }
    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) { progress.cancel() }
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

extension PhoneRanger: MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
                                withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        Task { @MainActor in
            guard self.phase == .searching, self.answer == nil else { return invitationHandler(false, nil) }
            self.answer = invitationHandler
            self.request = peerID.displayName
        }
    }
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor in if browser === self.browser, !self.peers.contains(peerID) { self.peers.append(peerID) } }
    }
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor in self.peers.removeAll { $0 == peerID } }
    }
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) { searchFailed() }
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) { searchFailed() }

    private nonisolated func searchFailed() {
        Task { @MainActor in self.message = "Searching failed. Allow Local Network for CellScope in Settings, and turn on Wi-Fi and Bluetooth." }
    }
}
