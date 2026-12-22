import XCTest
@testable import CellScopeCore

final class DirectionTests: XCTestCase {
    /// A simulated room: unknown device strength, unknown decay, a body that blocks, and reflections that
    /// stay put, so nearby readings share the same error as they do in real rooms.
    private func trial(_ seed: UInt64, walks: Bool) -> (error: Double, estimate: DirectionLocator.Estimate, truth: Double) {
        var rng = SplitMix64(state: seed)
        let angle = Double.random(in: 0..<2 * .pi, using: &rng), range = Double.random(in: 2...10, using: &rng)
        let device = (x: range * sin(angle), y: range * cos(angle))
        let power = -59 + 6 * rng.gaussian(), decay = Double.random(in: 1.9...3, using: &rng), body = Double.random(in: 5...14, using: &rng)
        let waves = (0..<12).map { _ in (kx: 2.5 * rng.gaussian(), ky: 2.5 * rng.gaussian(), phase: Double.random(in: 0..<2 * .pi, using: &rng)) }
        var poses = (0..<36).map { DirectionLocator.Pose(x: 0, y: 0, heading: Double($0) / 36 * 2 * .pi) }
        if walks {
            poses += (1...12).map { .init(x: 0, y: Double($0) * 0.3, heading: 0) }
            poses += (1...12).map { .init(x: Double($0) * 0.3, y: 3.6, heading: .pi / 2) }
        }
        var locator = DirectionLocator(model: BluetoothDistance())
        for p in poses {
            let dx = device.x - p.x, dy = device.y - p.y, d = max(0.5, hypot(dx, dy))
            let facing = (dx * sin(p.heading) + dy * cos(p.heading)) / d
            var echo = 0.0
            for w in waves { echo += sin(w.kx * p.x + w.ky * p.y + w.phase) }
            let direct: Double = power - 10 * decay * log10(d) - body * (1 - facing) / 2
            locator.add(rssi: direct + 4 * echo / 2.45 + 3 * rng.gaussian(), at: p)
        }
        let end = poses[poses.count - 1], e = locator.estimate(from: end)!
        let truth = atan2(device.x - end.x, device.y - end.y) - end.heading
        return (abs(remainder(e.bearing - truth, 2 * .pi)) * 180 / .pi, e, hypot(device.x - end.x, device.y - end.y))
    }

    func testDirectionInSimulatedRooms() {
        let walked = (0..<60).map { trial(UInt64($0) + 1, walks: true) }
        let turned = (0..<60).map { trial(UInt64($0) + 1, walks: false) }
        func median(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
        let good = walked.filter { $0.estimate.quality == .good }
        let distance = median(walked.map { abs($0.estimate.distance - $0.truth) })
        print("DIRECTION median error: turn \(median(turned.map(\.error)).rounded()), turn+walk \(median(walked.map(\.error)).rounded()) degrees;",
              "good \(good.count)/60 within 45: \(good.filter { $0.error < 45 }.count); distance error \(distance)")
        XCTAssertLessThan(median(turned.map(\.error)), 35)
        XCTAssertLessThan(median(walked.map(\.error)), 25)
        XCTAssertGreaterThan(Double(good.filter { $0.error < 45 }.count) / Double(max(1, good.count)), 0.85)
        XCTAssertLessThan(distance, 2.5)
    }

    func testNoFalseConfidence() {
        var locator = DirectionLocator(model: BluetoothDistance())
        let here = DirectionLocator.Pose(x: 0, y: 0, heading: 1)
        XCTAssertNil(locator.estimate(from: here))
        // Standing still and facing one way says little about direction.
        for _ in 0..<40 { locator.add(rssi: -70, at: here) }
        XCTAssertNotEqual(locator.estimate(from: here)?.quality, .good)
        XCTAssertEqual(locator.turnCoverage, 1 / 12, accuracy: 1e-9)
        XCTAssertEqual(locator.sidewaysSpread, 0, accuracy: 1e-6)
    }

    func testArrowTurnsWithThePhone() throws {
        var locator = DirectionLocator(model: BluetoothDistance())
        for i in 0..<36 {
            let h = Double(i) / 36 * 2 * .pi
            locator.add(rssi: -72 - 10 * (1 - cos(h - .pi / 2)) / 2, at: .init(x: 0, y: 0, heading: h))
        }
        let north = try XCTUnwrap(locator.estimate(from: .init(x: 0, y: 0, heading: 0)))
        let east = try XCTUnwrap(locator.estimate(from: .init(x: 0, y: 0, heading: .pi / 2)))
        XCTAssertEqual(north.bearing, .pi / 2, accuracy: 0.15)
        XCTAssertEqual(east.bearing, 0, accuracy: 0.15)
    }
}

final class TowerIdentityTests: XCTestCase {
    private let phone = GeoPoint(latitude: 41.5, longitude: -99.9)
    private let network = NetworkCode(mcc: 1, mnc: 1)
    private func tower(_ cell: Int?, _ lat: Double, mnc: Int? = 1, tac: Int? = 100, radio: String? = "LTE", name: String? = nil) -> TowerRecord {
        TowerRecord(name: name, position: .init(latitude: lat, longitude: -99.9), radio: radio, mcc: mnc == nil ? nil : 1, mnc: mnc, areaCode: tac, cellID: cell)
    }

    func testNetworkCodes() {
        XCTAssertEqual(NetworkCode("311-480"), NetworkCode(mcc: 311, mnc: 480))
        XCTAssertEqual(NetworkCode("311480"), NetworkCode(mcc: 311, mnc: 480))
        XCTAssertNil(NetworkCode("Verizon"))
        XCTAssertNil(NetworkCode("480"))
    }

    func testImportKeepsOnlyChosenNetwork() throws {
        let csv = "radio,mcc,net,area,cell,lat,lon\nLTE,1,1,7,257,41.5,-99.9\nLTE,1,2,7,258,41.5,-99.9\nLTE,,,7,259,41.5,-99.9"
        let r = try TowerDatasetImporter.parse(csv, network: network)
        XCTAssertEqual(r.towers.compactMap(\.cellID), [257, 259])
        XCTAssertEqual(r.rowsOtherNetwork, 1)
    }

    func testMatching() throws {
        let reading = FieldTestReading(cellID: 103315 << 8 | 1, areaCode: 100)
        func match(_ t: [TowerRecord], taught: [TowerRecord] = []) -> TowerIdentifier.Match? {
            TowerIdentifier.match(reading, network: network, near: phone, in: t.map { ($0, false) } + taught.map { ($0, true) })
        }
        XCTAssertNil(match([tower(103316 << 8 | 1, 41.51), tower(nil, 41.5)]))
        XCTAssertEqual(match([tower(103315 << 8 | 1, 41.51)])?.evidence, .exactCell)
        // A different sector still names the site, and sectors are averaged.
        let site = try XCTUnwrap(match([tower(103315 << 8 | 2, 41.51), tower(103315 << 8 | 3, 41.52)]))
        XCTAssertEqual(site.evidence, .sameSite)
        XCTAssertEqual(site.position.latitude, 41.515, accuracy: 1e-6)
        XCTAssertGreaterThan(site.disagreement, 500)
        // Same number on another carrier, or far away, is not a match.
        XCTAssertNil(match([tower(103315 << 8 | 1, 41.51, mnc: 2)]))
        XCTAssertNil(match([tower(103315 << 8 | 1, 45)]))
        XCTAssertEqual(match([tower(103315 << 8 | 1, 41.51, mnc: nil)])?.networkUnknown, true)
        XCTAssertEqual(match([tower(103315 << 8 | 1, 41.51, tac: 7)])?.areaDiffers, true)
        XCTAssertEqual(match([tower(103315 << 8 | 1, 41.51)], taught: [tower(103315 << 8 | 9, 41.6, name: "Mine")])?.name, "Mine")
    }

    func testNRSitesAreLessCertain() {
        let nci = 1_234_567 << 12 | 5
        let r = FieldTestReading(cellID: nci, band: "n77")
        XCTAssertEqual(TowerIdentifier.match(r, network: nil, near: phone, in: [(tower(nci + 1, 41.51, radio: "NR"), false)])?.evidence, .likelySite)
        XCTAssertEqual(TowerIdentifier.match(r, network: nil, near: phone, in: [(tower(nci, 41.51, radio: "NR"), false)])?.evidence, .exactCell)
        XCTAssertNil(SiteID(cellID: 1234, radio: "GSM"))
        XCTAssertEqual(SiteID(cellID: 26448641)?.number, 103315)
    }

    /// Drives past simulated towers with 8 dB shadowing and checks that stated probabilities hold up.
    func testSignalPatternIsCalibrated() throws {
        var confident = 0, right = 0, falseClaims = 0, misses: [Double] = []
        let frame = LocalFrame(origin: phone), trials = 60
        for seed in 0..<trials {
            var rng = SplitMix64(state: UInt64(seed) + 7)
            func place(_ r: Double) -> (x: Double, y: Double) { (Double.random(in: -r...r, using: &rng), Double.random(in: -r...r, using: &rng)) }
            var towers = (0..<12).map { _ in place(3500) }
            let serving = place(1800), isListed = seed % 3 != 0
            if isListed { towers[0] = serving }
            let decay = Double.random(in: 2.8...3.7, using: &rng), level = -11 + 7 * rng.gaussian()
            var readings: [SignalPattern.Reading] = []
            for _ in 0..<25 {
                let p = place(1500), d = max(30, hypot(p.x - serving.x, p.y - serving.y))
                let rsrp: Double = level - 10 * decay * log10(d) + 8 * rng.gaussian()
                readings.append(SignalPattern.Reading(position: frame.toGeo(x: p.x, y: p.y), rsrp: rsrp, cellID: 1))
            }
            let r = try SignalPattern.analyse(readings, candidates: towers.map { frame.toGeo(x: $0.x, y: $0.y) })
            XCTAssertEqual(r.candidates.reduce(r.unlisted, +), 1, accuracy: 1e-6)
            misses.append(r.estimate.distance(to: frame.toGeo(x: serving.x, y: serving.y)))
            if let best = r.candidates.max(), best > 0.7 {
                confident += 1
                if isListed, r.candidates[0] == best { right += 1 } else if !isListed { falseClaims += 1 }
            }
        }
        print("PATTERN confident \(confident)/\(trials), right \(right), unlisted but claimed \(falseClaims), median position error \(misses.sorted()[trials / 2].rounded()) m")
        XCTAssertGreaterThan(confident, 10)
        XCTAssertGreaterThan(Double(right) / Double(confident), 0.75)
        XCTAssertLessThan(misses.sorted()[trials / 2], 600)
    }

    func testSignalPatternNeedsSpread() {
        let one = SignalPattern.Reading(position: phone, rsrp: -90, cellID: 1)
        XCTAssertThrowsError(try SignalPattern.analyse(Array(repeating: one, count: 50), candidates: [])) { XCTAssertEqual($0 as? SignalPattern.Problem, .tooFewPlaces(1)) }
    }
}

final class TestPhoneReportTests: XCTestCase {
    private let code = "K7Q2MXAB"

    func testParsing() throws {
        let text = TestPhoneReport.template(code: code).replacingOccurrences(of: "[Latitude]", with: "41.5").replacingOccurrences(of: "[Longitude]", with: "-99,9")
            .replacingOccurrences(of: "[Carrier Name]", with: "Verizon").replacingOccurrences(of: "[Number of Signal Bars]", with: "3")
        let r = try TestPhoneReport.parse(text, code: code)
        XCTAssertEqual(r.position, GeoPoint(latitude: 41.5, longitude: -99.9))
        XCTAssertEqual(r.carrier, "Verizon")
        XCTAssertEqual(r.bars, 3)
        XCTAssertNil(r.radio, "An unconnected variable is missing, not a value")
    }

    func testRejectsOtherTexts() {
        func problem(_ t: String, _ c: String) -> TestPhoneReport.Problem? {
            do { _ = try TestPhoneReport.parse(t, code: c); return nil } catch { return error as? TestPhoneReport.Problem }
        }
        XCTAssertEqual(problem("CellScope WRONG234\nlat: 41.5\nlon: -99.9", code), .wrongCode)
        XCTAssertEqual(problem("CellScope \(code)X\nlat: 41.5\nlon: -99.9", code), .wrongCode)
        XCTAssertEqual(problem("lat: 1\nlon: 2", ""), .wrongCode)
        XCTAssertEqual(problem(TestPhoneReport.template(code: code), code), .noPosition)
        XCTAssertEqual(problem("\(code)\nlat: 141.5\nlon: 2", code), .noPosition)
        XCTAssertEqual(problem("\(code)\nlat: 0\nlon: 0", code), .noPosition)
    }

    func testAndroidReport() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_100)
        let r = try TestPhoneReport.parse("CellScope \(code)\nsent: 1800000000\nradio: LTE\nnet: 311-480\ncell: 26448641\ntac: 7\npci: 12\nband: B66\nrsrp: -97\nta: 9\nnear: 44/66486/-101;9999//-90;45//-110\nwifi: Home: 5G, -50 dBm", code: code, received: now)
        XCTAssertNil(r.position)
        XCTAssertEqual(r.cell, FieldTestReading(cellID: 26448641, areaCode: 7, pci: 12, rsrp: -97, band: "B66"))
        XCTAssertEqual(r.network, NetworkCode(mcc: 311, mnc: 480))
        XCTAssertEqual(r.neighbours, [.init(pci: 44, arfcn: 66486, rsrp: -101), .init(pci: 45, arfcn: nil, rsrp: -110)])
        XCTAssertEqual(r.timingAdvance, 9)
        XCTAssertEqual(r.wifi, "Home: 5G, -50 dBm")
        XCTAssertEqual(r.sent, Date(timeIntervalSince1970: 1_800_000_000))
    }

    func testAndroidWithoutSIM() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_100)
        let r = try TestPhoneReport.parse("CellScope \(code)\nboots: 41\nboot: 1800000050\nsim: none\nsvc: none\ncell: 26448641\nlat: 41.5\nlon: -99.9", code: code, received: now)
        XCTAssertEqual(r.bootCount, 41)
        XCTAssertEqual(r.booted, Date(timeIntervalSince1970: 1_800_000_050))
        XCTAssertEqual(r.hasSIM, false)
        XCTAssertEqual(r.onlyHears, true)
        // Just started: no position and no cell yet, but the restart itself is news.
        XCTAssertNil(try TestPhoneReport.parse("CellScope \(code)\nboots: 42", code: code).position)
    }

    func testCompass() {
        let p = GeoPoint(latitude: 41.5, longitude: -99.9)
        XCTAssertEqual(p.compass(to: GeoPoint(latitude: 41.6, longitude: -99.9)), "north")
        XCTAssertEqual(p.compass(to: GeoPoint(latitude: 41.5, longitude: -100)), "west")
        XCTAssertEqual(p.compass(to: GeoPoint(latitude: 41.4, longitude: -99.9)), "south")
    }
}

final class CellLocatorTests: XCTestCase {
    /// Phones placed at random among simulated towers, each using the strongest. Checks the error and the stated radius.
    func testEstimatesInSimulatedCities() {
        let frame = LocalFrame(origin: GeoPoint(latitude: 41.5, longitude: -99.9))
        func run(_ use: (CellLocator.Heard) -> CellLocator.Heard, towers limit: Int) -> (error: Double, radius: Double, inside: Double) {
            var errors: [Double] = [], radii: [Double] = [], inside = 0, trials = 100
            for seed in 0..<trials {
                var rng = SplitMix64(state: UInt64(seed) * 7 + 3)
                let decay = Double.random(in: 2.9...3.6, using: &rng)
                var heard: [CellLocator.Heard] = []
                for _ in 0..<30 {
                    let x = Double.random(in: -6000...6000, using: &rng), y = Double.random(in: -6000...6000, using: &rng), d = max(60, hypot(x, y))
                    let rsrp: Double = -11 - 10 * decay * log10(d) + 9 * rng.gaussian()
                    // Lists are out by a couple of hundred metres.
                    let listed = frame.toGeo(x: x + 200 * rng.gaussian(), y: y + 200 * rng.gaussian())
                    heard.append(.init(tower: listed, rsrp: rsrp, ranging: (d / 78).rounded(.down) * 78 + 78))
                }
                heard.sort { ($0.rsrp ?? -200) > ($1.rsrp ?? -200) }
                heard = heard.filter { ($0.rsrp ?? -200) > -125 }.prefix(limit).enumerated().map { $0.offset == 0 ? use($0.element) : .init(tower: $0.element.tower, rsrp: $0.element.rsrp) }
                guard let e = CellLocator.estimate(heard) else { trials -= 1; continue }
                let miss = e.center.distance(to: frame.origin)
                errors.append(miss); radii.append(e.radius)
                if miss <= e.radius { inside += 1 }
            }
            return (errors.sorted()[errors.count / 2], radii.sorted()[radii.count / 2], Double(inside) / Double(trials))
        }
        let one = run({ .init(tower: $0.tower, rsrp: $0.rsrp) }, towers: 1), four = run({ .init(tower: $0.tower, rsrp: $0.rsrp) }, towers: 4), timed = run({ $0 }, towers: 4)
        print("LOCATE one tower \(one); four \(four); four with timing \(timed)")
        // Over many trials neighbours cut the error by only 5 to 9%, so here they just must not make it worse.
        XCTAssertLessThan(four.error, one.error * 1.1)
        XCTAssertLessThan(timed.error, one.error)
        for r in [one, four, timed] { XCTAssertGreaterThan(r.inside, 0.7) }
        XCTAssertNil(CellLocator.estimate([]))
    }

    func testAmbiguousNeighbourIsIgnored() {
        let serving = GeoPoint(latitude: 41.5, longitude: -99.9)
        func t(_ lat: Double, _ pci: Int) -> TowerRecord { TowerRecord(position: GeoPoint(latitude: lat, longitude: -99.9), pci: pci) }
        XCTAssertNotNil(CellLocator.neighbour(pci: 5, near: serving, network: nil, in: [t(41.52, 5), t(41.521, 5), t(42.5, 5)]))
        XCTAssertNil(CellLocator.neighbour(pci: 5, near: serving, network: nil, in: [t(41.52, 5), t(41.55, 5)]))
        XCTAssertNil(CellLocator.neighbour(pci: 6, near: serving, network: nil, in: [t(41.52, 5)]))
    }
}

#if canImport(CryptoKit)
import CryptoKit

final class LinkCryptoTests: XCTestCase {
    /// Made with the Android app's own code, so the two stay compatible.
    func testMatchesAndroid() throws {
        func data(_ hex: String) -> Data { Data(stride(from: 0, to: hex.count, by: 2).map { i in UInt8(hex.dropFirst(i).prefix(2), radix: 16)! }) }
        let key = try LinkCrypto.key(code: "abcd-efgh-2345"), hello = Data(repeating: 1, count: 16)
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, data("e03f80d70018105b9d94a17b0e9d6420ca58eeea9f1ff0882cfdc133dadbb428"))
        let ask = data("0202020202020202020202029f38969a403cecf42df7fff64f1d7ba673a7c8260b7b"), answer = data("030303030303030303030303f584734439b09f6ed872bda45e5adb1d1a945d88d8a44b352c8cb436")
        XCTAssertEqual(try LinkCrypto.answer(answer, key: key, hello: hello, ask: ask), "CellScope é")
        XCTAssertThrowsError(try LinkCrypto.answer(answer, key: key, hello: Data(repeating: 9, count: 16), ask: ask), "A replayed answer must fail")
        XCTAssertThrowsError(try LinkCrypto.answer(answer, key: try LinkCrypto.key(code: "WRONGWRONG22"), hello: hello, ask: ask))
        XCTAssertEqual(try LinkCrypto.ask("report", key: key, hello: hello).count, ask.count)
    }
}
#endif
