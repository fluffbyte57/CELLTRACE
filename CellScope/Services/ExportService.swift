import Foundation

struct SessionExport: Codable, Sendable {
    struct Session: Codable, Sendable {
        var id: UUID
        var name: String
        var startedAt: Date
        var endedAt: Date?
    }

    var format = "cellscope.observations"
    var version = 1
    var exportedAt: Date
    var session: Session
    var provenance = ExportService.provenance
    var observations: [ObservationRecord]
}

enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case json, csv
    var id: String { rawValue }
}

enum ExportService {
    /// Travels with every JSON file so the data can be interpreted later without the app.
    static let provenance: [String: String] = [
        "latitude, longitude, horizontalAccuracy, altitude, verticalAccuracy, speed, course": "Measured by Core Location. Position of the phone, never of a tower. Metres, m/s, degrees true. Accuracy is a radius.",
        "locationTimestamp": "Time of the fix. May precede the observation timestamp.",
        "locationIsSimulated": "True when iOS flagged the fix as produced by software.",
        "radioTechnology, services, dataServiceID": "Measured: reported by CoreTelephony. Service identifiers are opaque iOS keys.",
        "serviceState": "Derived: inferred from radioTechnology and the cellular data path. iOS has no registration flag.",
        "pathStatus, pathInterface, isExpensive, isConstrained, cellularLinkQuality": "Measured: reported by the Network framework.",
        "carrierName": "See carrierSource. userEntered means typed by the user, because iOS withholds the carrier name.",
        "fieldTest": "User-entered: typed, or read from the user's screenshot of Apple's Field Test screen and checked by them. Not read from the modem by CellScope.",
        "shortcut": "Passed in by the user's shortcut, normally from Apple's Get Network Details action.",
    ]

    static let csvColumns = [
        "id", "session_id", "timestamp", "trigger", "change_summary",
        "latitude", "longitude", "horizontal_accuracy_m", "altitude_m", "vertical_accuracy_m",
        "speed_mps", "course_deg", "location_timestamp", "location_is_simulated",
        "radio_technology", "radio_technology_name", "service_count", "services", "data_service_id",
        "service_state_derived", "path_status", "path_interface", "is_expensive", "is_constrained", "cellular_link_quality",
        "carrier_name", "carrier_source",
        "user_cell_id", "user_tac", "user_pci", "user_arfcn", "user_rsrp_dbm", "user_rsrq_db", "user_sinr_db", "user_band",
        "shortcut_bars", "shortcut_radio_technology", "shortcut_carrier", "shortcut_country", "shortcut_roaming", "note",
    ]

    static func data(for export: SessionExport, format: ExportFormat) throws -> Data {
        switch format {
        case .json:
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .custom { date, e in
                var c = e.singleValueContainer()
                try c.encode(timestamp(date))
            }
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(export)
        case .csv:
            return Data(csv(export.observations).utf8)
        }
    }

    static func csv(_ records: [ObservationRecord]) -> String {
        var lines = [csvColumns.joined(separator: ",")]
        lines.reserveCapacity(records.count + 1)
        for r in records {
            func n(_ v: Double?) -> String { v.map { String($0) } ?? "" }
            func i(_ v: Int?) -> String { v.map { String($0) } ?? "" }
            func b(_ v: Bool?) -> String { v.map { $0 ? "true" : "false" } ?? "" }
            let f = r.fieldTest, s = r.shortcut
            let fields: [String] = [
                r.id.uuidString, r.sessionID.uuidString, timestamp(r.timestamp), r.trigger.rawValue, r.changeSummary ?? "",
                n(r.latitude), n(r.longitude), n(r.horizontalAccuracy), n(r.altitude), n(r.verticalAccuracy),
                n(r.speed), n(r.course), r.locationTimestamp.map(timestamp) ?? "", b(r.locationIsSimulated),
                r.radioTechnology ?? "", r.technology?.name ?? "", String(r.services.count),
                r.services.map { "\($0.id)=\($0.technology ?? "")" }.joined(separator: ";"), r.dataServiceID ?? "",
                r.serviceState.rawValue, r.pathStatus ?? "", r.pathInterface ?? "", b(r.isExpensive), b(r.isConstrained), r.cellularLinkQuality ?? "",
                r.carrierName ?? "", r.carrierSource?.rawValue ?? "",
                i(f?.cellID), i(f?.areaCode), i(f?.pci), i(f?.arfcn), n(f?.rsrp), n(f?.rsrq), n(f?.sinr), f?.band ?? "",
                i(s?.bars), s?.radioTechnology ?? "", s?.carrierName ?? "", s?.countryCode ?? "", b(s?.isRoaming), r.note ?? "",
            ]
            lines.append(fields.map(escape).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    static func fileName(for session: SessionExport.Session, format: ExportFormat) -> String {
        let safe = session.name.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        return "CellScope_\(String(safe).prefix(60)).\(format.rawValue)"
    }

    private static func escape(_ s: String) -> String {
        guard s.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func timestamp(_ d: Date) -> String {
        d.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}
