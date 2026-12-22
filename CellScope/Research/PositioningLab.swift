import Foundation
import Observation

/// State for the educational solver. Distances come only from the simulator or the user's keyboard.
@MainActor
@Observable
final class PositioningLabModel {
    struct Site: Identifiable, Hashable {
        var id = UUID()
        var name: String
        var position: GeoPoint
        var distance: Double?
        var sigma: Double = 100
        var provenance: Provenance = .userEntered
    }

    var sites: [Site] = [] { didSet { if sites != oldValue { solve() } } }
    /// Hand-placed simulated receiver. Never taken from GPS.
    var receiver: GeoPoint?
    var noise = 80.0
    var quantisation = RangeSimulator.Quantisation.none
    private var seed: UInt64 = 1

    private(set) var solution: TriangulationEngine.Solution?
    private(set) var solvedSites: [Site] = []
    private(set) var failure: String?

    init() { loadExample() }

    var isFullySimulated: Bool { !solvedSites.isEmpty && solvedSites.allSatisfy { $0.provenance == .simulated } }

    /// Fictional towers on open farmland, with a fictional receiver.
    func loadExample() {
        receiver = GeoPoint(latitude: 41.5030, longitude: -99.8950)
        sites = [
            Site(name: "Tower A", position: .init(latitude: 41.5230, longitude: -99.9300)),
            Site(name: "Tower B", position: .init(latitude: 41.5180, longitude: -99.8600)),
            Site(name: "Tower C", position: .init(latitude: 41.4780, longitude: -99.9050)),
        ]
        simulate()
    }

    func simulate(newNoise: Bool = false) {
        guard let receiver, !sites.isEmpty else { return }
        if newNoise { seed &+= 1 }
        let distances = RangeSimulator.distances(from: receiver, to: sites.map(\.position), noiseSigma: noise, quantisation: quantisation, seed: seed)
        let sigma = RangeSimulator.effectiveSigma(noiseSigma: noise, quantisation: quantisation)
        var next = sites
        for i in next.indices {
            next[i].distance = distances[i]
            next[i].sigma = sigma
            next[i].provenance = .simulated
        }
        sites = next
    }

    /// Follows a changed simulator setting, but never overwrites distances the user typed.
    func resimulateIfSimulated() {
        if isFullySimulated { simulate() }
    }

    private func solve() {
        solvedSites = sites.filter { $0.distance != nil }
        do {
            solution = try TriangulationEngine.solve(solvedSites.map { .init(position: $0.position, distance: $0.distance ?? 0, sigma: $0.sigma) })
            failure = nil
        } catch {
            solution = nil
            failure = error.localizedDescription
        }
    }
}
