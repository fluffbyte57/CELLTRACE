import AppIntents
import CoreLocation

/// Turns a Field Test screenshot into "which tower is this" in one step, so a shortcut on the Action
/// button can take the screenshot and get the answer without leaving Field Test.
struct IdentifyTower: AppIntent {
    static let title: LocalizedStringResource = "Identify Tower from Screenshot"
    static let description = IntentDescription("Reads a Field Test screenshot on this iPhone, saves the values, and looks for the tower in your Tower library.")

    @Parameter(title: "Screenshot", supportedTypeIdentifiers: ["public.image"]) var screenshot: IntentFile
    @Parameter(title: "Location", description: "The result of Get Current Location") var place: CLPlacemark?

    static var parameterSummary: some ParameterSummary { Summary("Identify the tower in \(\.$screenshot) near \(\.$place)") }

    /// Field Test spreads its values over several pages, so one from the last minute and a half is combined.
    @MainActor private static var previous: (reading: FieldTestReading, time: Date)?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard let model = AppModel.shared else { throw LogSignalReading.Problem.unavailable }
        var reading = try await FieldTestScanner.read(screenshot.data)
        guard !reading.isEmpty else { throw Problem.nothingFound }
        guard reading.problems.isEmpty else { throw Problem.unclear }
        if let old = Self.previous, old.time.timeIntervalSinceNow > -90, old.reading.canBeSameCell(as: reading) { reading.fill(from: old.reading) }
        Self.previous = (reading, .now)

        let fix = place?.location.flatMap(LocationFix.init) ?? model.location.recentFix
        try model.logger.log(reading, at: fix)
        guard reading.cellID != nil else {
            let text = "Saved. This page shows no cell ID. Run this again on the page that does, within 90 seconds."
            return .result(value: text, dialog: "\(text)")
        }
        let identity = await TowerIdentity.resolve(reading, phone: fix?.point, network: Preferences.network, in: model.container)
        let text = identity.sentence(from: fix?.point)
        return .result(value: text, dialog: "\(text)")
    }

    enum Problem: Error, CustomLocalizedStringResourceConvertible {
        case nothingFound, unclear
        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .nothingFound: "No Field Test values were found in this screenshot."
            case .unclear: "Some values were misread. Open Identify my tower in CellScope and check them there."
            }
        }
    }
}
