import AppIntents
import Foundation
import Observation
import SwiftData
import UserNotifications

/// Reports from a second phone the user owns and set up by hand: texts from its shortcut, or answers from
/// CellScope Link over Wi-Fi and Bluetooth. That phone shows a notification whenever it is sharing.
@MainActor
@Observable
final class TestPhone {
    private(set) var code: String
    private(set) var reports: [TestPhoneReport] = []
    /// Towers for the newest report.
    private(set) var identity: TowerIdentity?
    let android = AndroidLink()
    /// The other phone may use a different carrier, so it has its own network code. Android reports it by itself.
    var networkText: String { didSet { UserDefaults.standard.set(networkText, forKey: "testPhoneNetwork") } }

    /// Listen by Bluetooth, also with CellScope closed, and say when the Android phone has been switched on.
    var tellsWhenOn: Bool { didSet { UserDefaults.standard.set(tellsWhenOn, forKey: "testPhoneTellsWhenOn"); watch() } }

    static let kept = 30
    @ObservationIgnored private let watcher = PowerOnWatcher()
    @ObservationIgnored private let container: ModelContainer
    // Beside the observations, in the folder that is left out of backups.
    @ObservationIgnored private let file = URL.applicationSupportDirectory.appending(path: "CellScope/test-phone.json")

    init(container: ModelContainer) {
        self.container = container
        let saved = UserDefaults.standard.string(forKey: "testPhoneCode")
        code = saved ?? TestPhoneReport.newCode()
        networkText = UserDefaults.standard.string(forKey: "testPhoneNetwork") ?? ""
        tellsWhenOn = UserDefaults.standard.bool(forKey: "testPhoneTellsWhenOn")
        if saved == nil { UserDefaults.standard.set(code, forKey: "testPhoneCode") }
        reports = (try? JSONDecoder().decode([TestPhoneReport].self, from: Data(contentsOf: file))) ?? []
        watcher.onAnswer = { [weak self] in await self?.take($0, by: .bluetooth) }
        watch()
    }

    private func watch() { if tellsWhenOn { watcher.start(code: code) } else { watcher.stop() } }

    /// Takes an answer from CellScope Link and announces a restart the first time it is seen.
    private func take(_ text: String, by route: TestPhoneReport.Route) async {
        guard var r = try? TestPhoneReport.parse(text, code: code) else { return }
        r.route = route
        guard let stored = try? await add(r, replacingLive: true), let boots = stored.bootCount else { return }
        let key = "testPhoneBootCount", known = UserDefaults.standard.object(forKey: key) as? Int
        guard known != boots else { return }
        UserDefaults.standard.set(boots, forKey: key)
        // The first contact after pairing is not news.
        guard known != nil, tellsWhenOn else { return }
        let time = stored.booted.map { " at \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
        await notify("Your Android phone was turned on\(time)", Self.sentence(stored, identity), id: "boot-\(boots)")
    }

    private func notify(_ title: String, _ body: String, id: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        // Without permission this does nothing. The report is still kept.
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// Stores a report that came as a text, shows a notification and returns the same words.
    func receive(_ text: String) async throws -> String {
        let report = try await add(try TestPhoneReport.parse(text, code: code), replacingLive: false)
        let message = Self.sentence(report, identity)
        await notify("Test phone reported in", message, id: report.id.uuidString)
        return message
    }

    func startLink() {
        android.onReport = { [weak self] text in
            Task { await self?.take(text, by: .wifi) }
        }
        android.start(code: code)
    }

    /// Works out the towers again, for example after a list was imported.
    func refresh() async {
        guard let r = reports.first else { identity = nil; return }
        let (found, estimate) = await locate(r)
        guard reports.first?.id == r.id else { return }
        identity = found
        reports[0].estimate = estimate
    }

    /// Finds listed towers for a report. A Field Test reading from a screenshot stands in for a phone that cannot report its cell.
    func locate(_ r: TestPhoneReport, reading: FieldTestReading? = nil) async -> (TowerIdentity, CellLocator.Estimate?) {
        let cell = reading ?? r.cell, network = r.network ?? NetworkCode(networkText)
        let found = await TowerIdentity.resolve(cell, phone: r.position, network: network, in: container)
        guard let serving = found.match?.position else { return (found, nil) }
        var heard = [CellLocator.Heard(tower: serving, rsrp: cell.rsrp, ranging: reading == nil ? r.timingAdvance.map { (Double($0) + 0.5) * TimingAdvance.step(numerology: 0) } : nil)]
        if reading == nil { heard += await TowerIdentity.neighbours(r.neighbours, near: serving, network: network, in: container) }
        return (found, CellLocator.estimate(heard))
    }

    @discardableResult
    private func add(_ new: TestPhoneReport, replacingLive: Bool) async throws -> TestPhoneReport {
        var r = new
        let (found, estimate) = await locate(r)
        r.estimate = estimate
        // Live readings arrive every few seconds, so they update one entry instead of filling the list.
        if replacingLive, let top = reports.first, top.route != .text, r.received.timeIntervalSince(top.received) < 600 {
            r.id = top.id
            reports[0] = r
        } else { reports = Array(([r] + reports).prefix(Self.kept)) }
        identity = found
        try save()
        return r
    }

    func clear() throws { (reports, identity) = ([], nil); try save() }

    /// Unpairs: texts with the old code are ignored from now on.
    func renewCode() {
        code = TestPhoneReport.newCode()
        UserDefaults.standard.set(code, forKey: "testPhoneCode")
        UserDefaults.standard.removeObject(forKey: "testPhoneBootCount")
        watch()
    }

    private func save() throws { try JSONEncoder().encode(reports).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }

    /// Says what is known, and how, in the order that matters: the tower in use, then the nearest listed one.
    static func sentence(_ r: TestPhoneReport, _ identity: TowerIdentity?) -> String {
        var parts: [String] = []
        if let m = identity?.match {
            let name = m.name ?? identity?.site?.title ?? "a listed tower"
            parts.append("\(r.onlyHears == true ? "Hears" : "Using") \(name)\(r.position.map { ", \(Fmt.rough(max(1, $0.distance(to: m.position)))) \($0.compass(to: m.position)) of the phone" } ?? "").")
            if r.position == nil, let e = r.estimate { parts.append("No GPS. The towers put the phone within about \(Fmt.rough(e.radius)) of the point on the map.") }
        } else if let p = r.position {
            if let first = identity?.nearby.first, let d = first.distance {
                parts.append("Nearest listed tower: \(first.name), \(Fmt.rough(max(1, d))) \(p.compass(to: first.position)) of the phone.")
                if let far = identity?.nearby.dropFirst(2).first?.distance { parts.append("Three listed towers are within \(Fmt.rough(max(1, far))).") }
                parts.append(r.hasSIM == false ? "It has no SIM, so this is only the nearest tower." : "Inferred from its position. It may be using another tower.")
            } else { parts.append("No listed tower within about 15 km of it. Import a list for that area in Tower library.") }
        } else if r.cell.cellID == nil { parts.append("It has no position yet.")
        } else { parts.append("\(identity?.site?.title ?? "Its cell") is not in your lists, and there was no GPS, so its place is unknown.") }
        return parts.joined(separator: " ")
    }

    #if DEBUG
    /// A made-up Android phone without GPS, heard by three made-up towers, for the CI screenshot.
    func showExample() async {
        let c = LocalFrame(origin: GeoPoint(latitude: 41.503, longitude: -99.895))
        let context = ModelContext(container)
        for (i, p) in [(500.0, 900.0), (-1400, 200), (900, -1500)].enumerated() {
            context.insert(ReferenceTower(TowerRecord(name: "Simulated tower \(i + 1)", position: c.toGeo(x: p.0, y: p.1), radio: "LTE", mcc: 1, mnc: 1, areaCode: 7, cellID: (5000 + i) << 8 | 1, pci: 40 + i), source: "Simulated example"))
        }
        try? context.save()
        let text = "CellScope \(code)\ncarrier: Simulated\nradio: LTE with 5G\nnet: 001-01\ncell: \(5000 << 8 | 1)\ntac: 7\npci: 40\nband: B66\nrsrp: -99\nnear: 41//-108;42//-112\nbattery: 81%\nmodel: Simulated Android\nwifi: Example, -52 dBm, 5180 MHz"
        if let r = try? TestPhoneReport.parse(text, code: code) { _ = try? await add(r, replacingLive: false) }
    }
    #endif
}

struct LogTestPhoneReport: AppIntent {
    static let title: LocalizedStringResource = "Log Test Phone Report"
    static let description = IntentDescription("Reads a text sent by your own second phone and tells you the listed towers nearest to it.")

    @Parameter(title: "Message") var message: String
    static var parameterSummary: some ParameterSummary { Summary("Log test phone report from \(\.$message)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let model = AppModel.shared else { throw LogSignalReading.Problem.unavailable }
        do { return .result(value: try await model.testPhone.receive(message)) }
        catch TestPhoneReport.Problem.wrongCode { throw Problem.wrongCode }
        catch TestPhoneReport.Problem.noPosition { throw Problem.noPosition }
    }

    enum Problem: Error, CustomLocalizedStringResourceConvertible {
        case wrongCode, noPosition
        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .wrongCode: "This message does not contain your CellScope pairing code."
            case .noPosition: "The message has no usable position. Check the lat and lon lines in the test phone's shortcut."
            }
        }
    }
}
