import AppIntents
import Foundation
import Observation
import SwiftData
import UserNotifications

/// Receives reports from a second phone the user owns and set up by hand. Nothing here can contact
/// that phone or ask it for anything: it only reads texts the user's own automation passes in.
@MainActor
@Observable
final class TestPhone {
    private(set) var code: String
    private(set) var reports: [TestPhoneReport] = []
    /// The other phone may use a different carrier, so it has its own network code.
    var networkText: String { didSet { UserDefaults.standard.set(networkText, forKey: "testPhoneNetwork") } }

    static let kept = 30
    @ObservationIgnored private let container: ModelContainer
    // Beside the observations, in the folder that is left out of backups.
    @ObservationIgnored private let file = URL.applicationSupportDirectory.appending(path: "CellScope/test-phone.json")

    init(container: ModelContainer) {
        self.container = container
        let saved = UserDefaults.standard.string(forKey: "testPhoneCode")
        code = saved ?? TestPhoneReport.newCode()
        networkText = UserDefaults.standard.string(forKey: "testPhoneNetwork") ?? ""
        if saved == nil { UserDefaults.standard.set(code, forKey: "testPhoneCode") }
        reports = (try? JSONDecoder().decode([TestPhoneReport].self, from: Data(contentsOf: file))) ?? []
    }

    /// Stores a report, shows a notification and returns the same words.
    func receive(_ text: String) async throws -> String {
        let report = try TestPhoneReport.parse(text, code: code)
        reports = Array(([report] + reports).prefix(Self.kept))
        try save()
        let message = Self.sentence(report, await identity(of: report).nearby)
        let content = UNMutableNotificationContent()
        content.title = "Test phone reported in"
        content.body = message
        content.sound = .default
        // Without permission this does nothing, and the shortcut still gets the text.
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: report.id.uuidString, content: content, trigger: nil))
        return message
    }

    /// With no reading this gives only the listed towers near the report. With one, it looks for the real cell.
    func identity(of report: TestPhoneReport, reading: FieldTestReading = .init()) async -> TowerIdentity {
        await TowerIdentity.resolve(reading, phone: report.position, network: NetworkCode(networkText), in: container)
    }

    func clear() throws { reports = []; try save() }

    /// Unpairs: texts with the old code are ignored from now on.
    func renewCode() {
        code = TestPhoneReport.newCode()
        UserDefaults.standard.set(code, forKey: "testPhoneCode")
    }

    private func save() throws { try JSONEncoder().encode(reports).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }

    static func sentence(_ r: TestPhoneReport, _ nearby: [TowerIdentity.Place]) -> String {
        guard let first = nearby.first, let d = first.distance else { return "No listed tower within about 15 km of it. Import a list for that area in Tower library." }
        var s = "Nearest listed tower: \(first.name), \(Fmt.rough(max(1, d))) \(r.position.compass(to: first.position)) of the phone."
        if nearby.count >= 3, let far = nearby[2].distance { s += " Three listed towers are within \(Fmt.rough(max(1, far)))." }
        return s + " Inferred from its position. It may be using another tower."
    }

    #if DEBUG
    func showExample() { reports = [TestPhoneReport(received: .now, position: GeoPoint(latitude: 41.503, longitude: -99.895), carrier: "Simulated", radio: "5G", bars: 3)] }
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
