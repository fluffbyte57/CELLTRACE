import AppIntents

/// Lets the user's own shortcut hand over what Apple's "Get Network Details" action reports.
/// iOS gives Shortcuts live signal bars and the carrier name but gives apps neither.
struct LogSignalReading: AppIntent {
    static let title: LocalizedStringResource = "Log Signal Reading"
    static let description = IntentDescription("Saves cellular details from Get Network Details as a CellScope observation. The reading stays on this iPhone.")

    @Parameter(title: "Signal Bars") var bars: Int?
    @Parameter(title: "Radio Technology") var radioTechnology: String?
    @Parameter(title: "Carrier Name") var carrierName: String?
    @Parameter(title: "Country Code") var countryCode: String?
    @Parameter(title: "Roaming") var isRoaming: Bool?

    static var parameterSummary: some ParameterSummary {
        Summary("Log \(\.$bars) signal bars") { \.$radioTechnology; \.$carrierName; \.$countryCode; \.$isRoaming }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let model = AppModel.shared else { throw Problem.unavailable }
        let reading = ShortcutReading(bars: bars, radioTechnology: radioTechnology, carrierName: carrierName, countryCode: countryCode, isRoaming: isRoaming)
        guard reading != ShortcutReading() else { throw Problem.empty }
        try model.logger.log(reading)
        return .result(value: reading.summary)
    }

    enum Problem: Error, CustomLocalizedStringResourceConvertible {
        case unavailable, empty
        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .unavailable: "CellScope could not open its storage."
            case .empty: "Connect at least one value from Get Network Details."
            }
        }
    }
}
