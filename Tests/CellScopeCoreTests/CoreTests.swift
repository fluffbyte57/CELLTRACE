import XCTest
@testable import CellScopeCore

final class TriangulationTests: XCTestCase {
    let towers = [GeoPoint(latitude: 40.02, longitude: -100.03), GeoPoint(latitude: 40.03, longitude: -99.98), GeoPoint(latitude: 39.98, longitude: -100.0)]
    let receiver = GeoPoint(latitude: 40.008, longitude: -100.004)

    func anchors(_ t: [GeoPoint], _ r: GeoPoint, noise: Double, seed: UInt64 = 1) -> [TriangulationEngine.Anchor] {
        let d = RangeSimulator.distances(from: r, to: t, noiseSigma: noise, quantisation: .none, seed: seed)
        return zip(t, d).map { .init(position: $0, distance: $1, sigma: max(noise, 1)) }
    }

    func testExactDistancesRecoverPosition() throws {
        let s = try TriangulationEngine.solve(anchors(towers, receiver, noise: 0))
        XCTAssertLessThan(s.position.distance(to: receiver), 0.01)
        XCTAssertLessThan(s.rmsResidual, 0.01)
        XCTAssertNil(s.alternative)
    }

    func testLocalFrameAgreesWithGreatCircle() {
        let f = LocalFrame(origin: towers[0])
        for t in towers {
            let p = f.toLocal(t)
            let back = f.toGeo(x: p.x, y: p.y)
            XCTAssertLessThan(back.distance(to: t), 1e-3)
            // Sphere vs ellipsoid differ by up to ~0.5%.
            XCTAssertEqual(hypot(p.x, p.y), towers[0].distance(to: t), accuracy: 0.006 * max(1, hypot(p.x, p.y)))
        }
    }

    /// The uncertainty shown must mean what it says: about 95% of trials fall inside the ellipse.
    func testEllipseCoverage() throws {
        var inside = 0
        let trials = 2000
        for i in 0..<trials {
            let s = try TriangulationEngine.solve(anchors(towers, receiver, noise: 100, seed: UInt64(i)))
            let p = LocalFrame(origin: s.position).toLocal(receiver), b = s.ellipse95.bearing * .pi / 180
            let u = p.x * sin(b) + p.y * cos(b), v = p.x * cos(b) - p.y * sin(b)
            if pow(u / s.ellipse95.semiMajor, 2) + pow(v / s.ellipse95.semiMinor, 2) <= 1 { inside += 1 }
        }
        XCTAssertEqual(Double(inside) / Double(trials), 0.95, accuracy: 0.02)
    }

    func testEllipsePointsLieOnEllipse() {
        let e = TriangulationEngine.Ellipse(semiMajor: 500, semiMinor: 100, bearing: 90)
        let pts = TriangulationEngine.ellipsePoints(center: receiver, e, count: 4)
        XCTAssertEqual(LocalFrame(origin: receiver).toLocal(pts[0]).x, 500, accuracy: 0.01) // major axis points east
    }

    func testCollinearTowersReportMirrorSolution() throws {
        let line = [-0.05, 0, 0.05].map { GeoPoint(latitude: 40, longitude: -100 + $0) }
        let s = try TriangulationEngine.solve(anchors(line, GeoPoint(latitude: 40.02, longitude: -99.99), noise: 0))
        let alt = try XCTUnwrap(s.alternative)
        XCTAssertEqual(s.position.latitude - 40, -(alt.latitude - 40), accuracy: 1e-5)
        XCTAssertEqual(abs(s.position.latitude - 40), 0.02, accuracy: 1e-4)
    }

    func testFailures() {
        XCTAssertThrowsError(try TriangulationEngine.solve(Array(anchors(towers, receiver, noise: 0).prefix(2)))) { XCTAssertEqual($0 as? TriangulationEngine.Failure, .tooFewAnchors) }
        XCTAssertThrowsError(try TriangulationEngine.solve(anchors([towers[0], towers[0], towers[1]], receiver, noise: 0))) { XCTAssertEqual($0 as? TriangulationEngine.Failure, .duplicateAnchors) }
        var bad = anchors(towers, receiver, noise: 0); bad[0].sigma = 0
        XCTAssertThrowsError(try TriangulationEngine.solve(bad)) { XCTAssertEqual($0 as? TriangulationEngine.Failure, .invalidInput) }
        let line = [-0.05, 0, 0.05].map { GeoPoint(latitude: 40, longitude: -100 + $0) }
        XCTAssertThrowsError(try TriangulationEngine.solve(anchors(line, GeoPoint(latitude: 40, longitude: -99.9), noise: 0))) { XCTAssertEqual($0 as? TriangulationEngine.Failure, .poorGeometry) }
    }

    func testInconsistentDistancesAreFlagged() throws {
        let a = towers.map { TriangulationEngine.Anchor(position: $0, distance: 100, sigma: 50) }
        XCTAssertGreaterThan(try TriangulationEngine.solve(a).reducedChiSquare, 100)
    }

    func testDateLine() throws {
        let t = [GeoPoint(latitude: 0.02, longitude: 179.98), GeoPoint(latitude: 0.02, longitude: -179.97), GeoPoint(latitude: -0.03, longitude: 179.99)]
        let r = GeoPoint(latitude: 0, longitude: -179.995)
        XCTAssertLessThan(try TriangulationEngine.solve(anchors(t, r, noise: 0)).position.distance(to: r), 0.1)
    }
}

final class ImporterTests: XCTestCase {
    func testHeaderlessOpenCelliD() throws {
        let csv = "LTE,310,260,1234,26448641,0,-100.01,40.01,1500,12,1,1459743588,1488347104,-95\nGSM,310,410,7,9,-1,-101.5,40.0,0,1,1,0,0,0\n"
        let r = try TowerDatasetImporter.parse(csv)
        XCTAssertEqual(r.rowsRead, 2)
        let t = r.towers[0]
        XCTAssertEqual([t.mcc, t.mnc, t.areaCode, t.cellID, t.pci], [310, 260, 1234, 26448641, 0])
        XCTAssertEqual(t.position, GeoPoint(latitude: 40.01, longitude: -100.01))
        XCTAssertEqual(t.averageSignal, -95)
        XCTAssertNil(r.towers[1].averageSignal)
        XCTAssertNil(r.towers[1].range)
        XCTAssertNil(r.towers[1].pci)
    }

    func testHeaderAliasesQuotesAndBadRows() throws {
        let csv = "\u{FEFF}Name,Latitude,Longitude,TAC\r\n\"Hill, \"\"North\"\"\",40,-100,55\r\nbad,x,y,1\r\nnull,0,0,1\r\n"
        let r = try TowerDatasetImporter.parse(csv)
        XCTAssertEqual(r.towers.count, 1)
        XCTAssertEqual(r.towers[0].name, "Hill, \"North\"")
        XCTAssertEqual(r.towers[0].areaCode, 55)
        XCTAssertEqual(r.rowsInvalid, 2)
    }

    func testHeaderStartingWithLatitudeAndFirstRowKept() throws {
        let r = try TowerDatasetImporter.parse("lat,lon\n40,-100\n41,-100")
        XCTAssertEqual(r.towers.count, 2)
    }

    func testAreaLimitAndErrors() throws {
        let csv = "lat,lon\n40,-100\n40.001,-100\n40.002,-100\n50,-100\n"
        let area = TowerDatasetImporter.Area(center: GeoPoint(latitude: 40, longitude: -100), radius: 5000)
        XCTAssertEqual(try TowerDatasetImporter.parse(csv, area: area).rowsOutsideArea, 1)
        let limited = try TowerDatasetImporter.parse(csv, limit: 2)
        XCTAssertTrue(limited.truncated)
        XCTAssertEqual(limited.towers.count, 2)
        XCTAssertFalse(try TowerDatasetImporter.parse("lat,lon\n1,1\n2,2", limit: 2).truncated)
        XCTAssertThrowsError(try TowerDatasetImporter.parse("a,b\n1,2")) { XCTAssertEqual($0 as? TowerDatasetImporter.Failure, .missingColumns) }
        XCTAssertThrowsError(try TowerDatasetImporter.parse("lat,lon\n")) { XCTAssertEqual($0 as? TowerDatasetImporter.Failure, .noRows) }
    }

    func testStreamingAcrossChunksAndCompressed() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
        defer { try? FileManager.default.removeItem(at: url) }
        var s = "lat,lon,cell\n"
        for i in 0..<120_000 { s += "40.\(100_000 + i),-100.5,\(i)\n" }
        try Data(s.dropLast().utf8).write(to: url)
        let r = try TowerDatasetImporter.load(url: url, area: nil, limit: 200_000)
        XCTAssertEqual(r.towers.count, 120_000)
        XCTAssertEqual(r.rowsInvalid, 0)
        XCTAssertEqual(r.towers.last?.cellID, 119_999)
        try Data([0x1F, 0x8B, 8, 0]).write(to: url)
        XCTAssertThrowsError(try TowerDatasetImporter.load(url: url, area: nil)) { XCTAssertEqual($0 as? TowerDatasetImporter.Failure, .compressed) }
    }
}

final class CellularTests: XCTestCase {
    let nr = "CTRadioAccessTechnologyNRNSA", lte = "CTRadioAccessTechnologyLTE"

    func testDecoding() {
        XCTAssertEqual(RadioTechnology(rawValue: nr).generation, .g5)
        XCTAssertEqual(RadioTechnology(rawValue: lte).name, "LTE")
        XCTAssertEqual(RadioTechnology(rawValue: "CTRadioAccessTechnologyFuture").name, "Future")
        XCTAssertNil(CarrierInfo.clean("--"))
        XCTAssertNil(CarrierInfo.clean("65535"))
        XCTAssertEqual(CarrierInfo.clean("Acme"), "Acme")
    }

    func testActiveTechnologyNeverGuesses() {
        var s = CellularSnapshot(services: [.init(id: "1", technology: lte), .init(id: "2", technology: nr)])
        XCTAssertNil(s.activeTechnology)
        s.dataServiceID = "2"
        XCTAssertEqual(s.activeTechnology, nr)
        XCTAssertEqual(CellularSnapshot().serviceState, .notReported)
    }

    func testChanges() {
        let a = CellularSnapshot(services: [.init(id: "1", technology: lte)], dataServiceID: "1")
        var b = a
        b.path = PathInfo(status: "satisfied", interface: "wifi", isExpensive: false, isConstrained: false)
        b.cellularLinkQuality = "good"
        XCTAssertEqual(b.changes(since: a), []) // first async values are not changes
        var c = b
        c.services = [.init(id: "1", technology: nr)]
        c.path?.interface = "cellular"
        XCTAssertEqual(c.changes(since: b), ["Radio: LTE → 5G NR (NSA)", "Route: wifi → cellular"])
    }

    func testFieldTest() {
        XCTAssertEqual(FieldTestReading(rsrp: 95).problems.count, 1)
        XCTAssertTrue(FieldTestReading(cellID: 26448641, pci: 300, rsrp: -95, rsrq: -11, sinr: 12).problems.isEmpty)
        let split = FieldTestReading.splitLTE(cellID: 26448641)
        XCTAssertEqual(split?.eNodeB, 103315)
        XCTAssertEqual(split?.sector, 1)
    }
}

final class LoggingTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000), sid = UUID()

    func testSampling() {
        let p = SamplingPolicy(), a = GeoPoint(latitude: 40, longitude: -100)
        let near = GeoPoint(latitude: 40.0001, longitude: -100), far = GeoPoint(latitude: 40.001, longitude: -100)
        let last = SamplingPolicy.Last(time: t0, point: a)
        XCTAssertTrue(p.shouldRecordMovement(to: a, accuracy: 5, at: t0, last: nil))
        XCTAssertFalse(p.shouldRecordMovement(to: far, accuracy: 5, at: t0 + 2, last: last))
        XCTAssertFalse(p.shouldRecordMovement(to: near, accuracy: 5, at: t0 + 10, last: last))
        XCTAssertTrue(p.shouldRecordMovement(to: far, accuracy: 5, at: t0 + 10, last: last))
        XCTAssertFalse(p.shouldRecordMovement(to: far, accuracy: 500, at: t0 + 10, last: last))
        XCTAssertFalse(p.shouldRecordHeartbeat(at: t0 + 30, last: last))
        XCTAssertTrue(p.shouldRecordHeartbeat(at: t0 + 60, last: last))
    }

    func testIntervals() {
        func r(_ s: Double, _ t: String?, _ trigger: ObservationTrigger = .heartbeat) -> ObservationRecord {
            var o = ObservationRecord(sessionID: sid, timestamp: t0 + s, trigger: trigger); o.radioTechnology = t; return o
        }
        let i = TechnologyInterval.build(from: [r(0, "A"), r(60, "A"), r(90, "B"), r(120, "B"), r(1000, "B"), r(1010, "B", .resumed)], maxGap: 180)
        XCTAssertEqual(i.map(\.technology), ["A", "B", "B", "B"])
        XCTAssertEqual(i.map { $0.end.timeIntervalSince($0.start) }, [90, 30, 0, 0])
    }

    func testExportRoundTrip() throws {
        var o = ObservationRecord(sessionID: sid, timestamp: t0, trigger: .networkChange)
        o.latitude = 40.1; o.longitude = -100.2; o.note = "a \"quoted\", note\nline 2"
        o.apply(CellularSnapshot(services: [.init(id: "1", technology: "CTRadioAccessTechnologyLTE")]), carrierLabel: " My Carrier ")
        XCTAssertEqual(o.carrierSource, .userEntered)
        let e = SessionExport(exportedAt: t0, session: .init(id: sid, name: "Walk / 1", startedAt: t0), observations: [o])

        let json = try ExportService.data(for: e, format: .json)
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { try Date($0.singleValueContainer().decode(String.self), strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
        XCTAssertEqual(try d.decode(SessionExport.self, from: json).observations, [o])

        let csv = ExportService.csv([o])
        XCTAssertTrue(csv.contains("\"a \"\"quoted\"\", note\nline 2\""))
        let empty = ObservationRecord(sessionID: sid, timestamp: t0, trigger: .manual)
        let row = ExportService.csv([empty]).components(separatedBy: "\r\n")[1]
        XCTAssertEqual(row.split(separator: ",", omittingEmptySubsequences: false).count, ExportService.csvColumns.count)
        XCTAssertEqual(ExportService.fileName(for: e.session, format: .csv), "CellScope_Walk___1.csv")
    }

    func testCoordinatePrecisionFollowsAccuracy() {
        XCTAssertEqual(CoordinateFormat.decimals(forAccuracy: 5), 5)
        XCTAssertEqual(CoordinateFormat.decimals(forAccuracy: 3000), 2)
        XCTAssertEqual(CoordinateFormat.latitude(-33.5, accuracy: 3000), "33.50° S")
    }
}
