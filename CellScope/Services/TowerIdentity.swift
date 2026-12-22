import Foundation
import SwiftData

/// Everything CellScope can say about which tower a Field Test reading came from.
struct TowerIdentity: Sendable {
    struct Place: Hashable, Sendable, Identifiable {
        var id: UUID
        var name: String
        var position: GeoPoint
        var distance: Double?
    }

    struct Guess: Sendable { var place: Place; var probability: Double }

    var site: SiteID?
    var match: TowerIdentifier.Match?
    /// From signal strength at several places. Separate from an ID match, and always weaker.
    var guess: Guess?
    var pattern: SignalPattern.Result?
    var placesRecorded = 0
    var needsMoreSpread = false
    /// Listed towers near the phone. Being near is not evidence that the phone uses one.
    var nearby: [Place] = []

    /// One sentence, for the Shortcuts action.
    func sentence(from phone: GeoPoint?) -> String {
        func away(_ p: GeoPoint) -> String { phone.map { ", \(Fmt.rough(max(1, $0.distance(to: p)))) away" } ?? "" }
        if let m = match {
            let name = m.name ?? site?.title ?? "A listed tower"
            return "\(name)\(away(m.position)). \(m.evidence.title)."
        }
        if let g = guess { return "\(g.probability >= 0.7 ? "Probably" : "Possibly") \(g.place.name)\(away(g.place.position)), \(Int(g.probability * 100))% from signal pattern." }
        let ending = nearby.first.map { " The nearest listed tower is \($0.name)\(away($0.position)), which may not be the one in use." } ?? ""
        return "\(site?.title ?? "This reading") does not match a listed tower.\(ending)"
    }

    static func resolve(_ reading: FieldTestReading, phone: GeoPoint?, network: NetworkCode?, in container: ModelContainer) async -> TowerIdentity {
        await Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            var out = TowerIdentity(site: SiteID(cellID: reading.cellID, band: reading.band))
            if let site = out.site {
                let low = site.cellIDs.lowerBound, high = site.cellIDs.upperBound
                let rows = (try? context.fetch(FetchDescriptor<ReferenceTower>(predicate: #Predicate { ($0.cellID ?? -1) >= low && ($0.cellID ?? -1) <= high }))) ?? []
                out.match = TowerIdentifier.match(reading, network: network, near: phone, in: rows.map { ($0.record, $0.source == ReferenceTower.linkedSource) })
            }

            // Listed towers around the phone, one entry per spot, leaving out other networks when known.
            var places: [Place] = []
            if let phone {
                let span = 0.15, west = phone.longitude - span / max(0.2, cos(phone.latitude * .pi / 180)), east = 2 * phone.longitude - west
                let south = phone.latitude - span, north = phone.latitude + span
                let rows = (try? context.fetch(FetchDescriptor<ReferenceTower>(predicate: #Predicate {
                    $0.latitude > south && $0.latitude < north && $0.longitude > west && $0.longitude < east
                }))) ?? []
                var seen = Set<[Int]>()
                for t in rows {
                    if let network, let mcc = t.mcc, let mnc = t.mnc, NetworkCode(mcc: mcc, mnc: mnc) != network { continue }
                    guard seen.insert([Int((t.latitude * 2000).rounded()), Int((t.longitude * 2000).rounded())]).inserted else { continue }
                    places.append(Place(id: t.id, name: t.title, position: t.position, distance: phone.distance(to: t.position)))
                }
                places.sort { ($0.distance ?? 0) < ($1.distance ?? 0) }
                out.nearby = Array(places.prefix(30))
            }

            guard let site = out.site else { return out }
            let trigger = ObservationTrigger.fieldTest.rawValue
            let marks = ((try? context.fetch(FetchDescriptor<NetworkObservation>(predicate: #Predicate { $0.triggerRaw == trigger }))) ?? []).compactMap(\.record)
            let readings = marks.compactMap { r -> SignalPattern.Reading? in
                guard let f = r.fieldTest, let cell = f.cellID, let rsrp = f.rsrp, let p = r.point, SiteID(cellID: cell, band: f.band) == site,
                      (r.horizontalAccuracy ?? .infinity) < 200, abs(r.timestamp.timeIntervalSince(r.locationTimestamp ?? r.timestamp)) < 60 else { return nil }
                return .init(position: p, rsrp: rsrp, cellID: cell)
            }
            do {
                let result = try SignalPattern.analyse(readings, candidates: places.map(\.position))
                out.pattern = result
                out.placesRecorded = result.places
                if let best = result.candidates.indices.max(by: { result.candidates[$0] < result.candidates[$1] }), result.candidates[best] >= 0.5 {
                    out.guess = Guess(place: places[best], probability: result.candidates[best])
                }
            } catch SignalPattern.Problem.tooFewPlaces(let n) { out.placesRecorded = n }
            catch { out.placesRecorded = SignalPattern.placesNeeded; out.needsMoreSpread = true }
            return out
        }.value
    }
}

extension TowerIdentity {
    /// Neighbour cells whose PCI points to exactly one listed place near the serving tower.
    static func neighbours(_ heard: [TestPhoneReport.Neighbour], near serving: GeoPoint, network: NetworkCode?, in container: ModelContainer) async -> [CellLocator.Heard] {
        guard !heard.isEmpty else { return [] }
        return await Task.detached(priority: .userInitiated) {
            let span = 0.1, wide = span / max(0.2, cos(serving.latitude * .pi / 180))
            let south = serving.latitude - span, north = serving.latitude + span, west = serving.longitude - wide, east = serving.longitude + wide
            let rows = (try? ModelContext(container).fetch(FetchDescriptor<ReferenceTower>(predicate: #Predicate {
                $0.pci != nil && $0.latitude > south && $0.latitude < north && $0.longitude > west && $0.longitude < east
            }))) ?? []
            let towers = rows.map(\.record)
            return heard.compactMap { n in
                CellLocator.neighbour(pci: n.pci, near: serving, network: network, in: towers).map { .init(tower: $0, rsrp: n.rsrp) }
            }
        }.value
    }
}

extension TowerIdentifier.Evidence {
    var title: String {
        switch self {
        case .taught: "You linked this cell to this tower"
        case .exactCell: "Exact cell ID match"
        case .sameSite: "Another sector of the same site is listed here"
        case .likelySite: "Probably the same 5G site"
        }
    }
}

extension ReferenceTower {
    static let linkedSource = "Linked by you"

    var record: TowerRecord {
        TowerRecord(name: name, position: position, radio: radio, mcc: mcc, mnc: mnc, areaCode: areaCode, cellID: cellID, pci: pci,
                    range: range, samples: samples, averageSignal: averageSignal)
    }

    /// Remembers that a site's cells come from this place, replacing any earlier link for the same site.
    @MainActor
    static func link(_ reading: FieldTestReading, name: String, at position: GeoPoint, network: NetworkCode?, in context: ModelContext) throws {
        guard let site = SiteID(cellID: reading.cellID, band: reading.band) else { return }
        let source = linkedSource, low = site.cellIDs.lowerBound, high = site.cellIDs.upperBound
        let old = try context.fetch(FetchDescriptor<ReferenceTower>(predicate: #Predicate { $0.source == source && ($0.cellID ?? -1) >= low && ($0.cellID ?? -1) <= high }))
        old.forEach(context.delete)
        var t = TowerRecord(name: name, position: position, radio: site.isNR ? "NR" : "LTE")
        (t.mcc, t.mnc, t.areaCode, t.cellID, t.pci) = (network?.mcc, network?.mnc, reading.areaCode, reading.cellID, reading.pci)
        context.insert(ReferenceTower(t, source: source))
        try context.save()
    }
}
