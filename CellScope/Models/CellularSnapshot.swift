import Foundation

/// Where a value came from. Shown beside values in the UI and written to every export.
enum Provenance: String, Codable, Sendable {
    case measured, derived, userEntered, external, simulated
}

struct CellularService: Codable, Hashable, Sendable, Identifiable {
    /// Opaque key assigned by iOS. It is not an ICCID, IMSI or phone number.
    let id: String
    /// Raw `CTRadioAccessTechnology…` string, or nil when iOS lists the service without one.
    let technology: String?
}

/// What iOS returned for the deprecated CTCarrier fields, with placeholders already removed.
struct CarrierInfo: Codable, Hashable, Sendable {
    var name: String?
    var mcc: String?
    var mnc: String?
    var isoCountry: String?

    var isEmpty: Bool { name == nil && mcc == nil && mnc == nil && isoCountry == nil }

    /// Since iOS 16.4 CTCarrier returns "--" and "65535" rather than real data.
    static func clean(_ value: String?) -> String? {
        guard let v = value?.trimmingCharacters(in: .whitespaces), !v.isEmpty, v != "--", v != "65535" else { return nil }
        return v
    }
}

struct PathInfo: Codable, Hashable, Sendable {
    var status: String        // satisfied | unsatisfied | requiresConnection
    var interface: String     // wifi | cellular | wired | other | none
    var isExpensive: Bool
    var isConstrained: Bool
}

enum ServiceState: String, Codable, Sendable {
    case registered, dataPathOnly, notReported

    var title: String {
        switch self {
        case .registered: "Registered (inferred)"
        case .dataPathOnly: "Data path up"
        case .notReported: "Not reported"
        }
    }

    var explanation: String {
        switch self {
        case .registered: "iOS reports a radio technology for at least one service, which implies registration. iOS has no direct registration flag."
        case .dataPathOnly: "A cellular data path is available, but iOS did not report a radio technology."
        case .notReported: "iOS reported no radio technology and no cellular data path. That can mean airplane mode, no SIM or no coverage, but it does not prove there is no cellular connection."
        }
    }
}

struct CellularSnapshot: Hashable, Sendable {
    var services: [CellularService] = []
    var dataServiceID: String?
    var carrier = CarrierInfo()
    /// Default route. nil until the first callback arrives.
    var path: PathInfo?
    /// Whether a cellular data path is available, even while Wi-Fi is preferred.
    var cellularPathAvailable: Bool?
    /// iOS 26+: good | moderate | minimal. nil = no measurement.
    var cellularLinkQuality: String?
    /// Whether the user has turned off cellular data for this app. nil = unknown.
    var cellularDataRestricted: Bool?

    /// The data service's technology; falls back to a lone reporting service, never to a guess between two.
    var activeTechnology: String? {
        if let id = dataServiceID, let t = services.first(where: { $0.id == id })?.technology { return t }
        let reporting = services.compactMap(\.technology)
        return reporting.count == 1 ? reporting[0] : nil
    }

    var serviceState: ServiceState {
        if services.contains(where: { $0.technology != nil }) { return .registered }
        return cellularPathAvailable == true ? .dataPathOnly : .notReported
    }

    /// Human-readable differences. The first value of an asynchronous field is not a change.
    func changes(since old: CellularSnapshot) -> [String] {
        var out: [String] = []
        func label(_ raw: String?) -> String { raw.map { RadioTechnology(rawValue: $0).name } ?? "none" }

        let ids = Set(services.map(\.id)).union(old.services.map(\.id)).sorted()
        for (index, id) in ids.enumerated() {
            let new = services.first { $0.id == id }, prev = old.services.first { $0.id == id }
            if new?.technology != prev?.technology {
                let prefix = ids.count > 1 ? "Service \(index + 1): " : "Radio: "
                out.append(prefix + "\(label(prev?.technology)) → \(label(new?.technology))")
            } else if (new == nil) != (prev == nil) {
                out.append("Service entry \(new == nil ? "removed" : "added")")
            }
        }
        if dataServiceID != old.dataServiceID { out.append("Active data service changed") }
        if let a = old.path, let b = path {
            if a.interface != b.interface { out.append("Route: \(a.interface) → \(b.interface)") }
            else if a.status != b.status { out.append("Path: \(a.status) → \(b.status)") }
        }
        if let a = old.cellularPathAvailable, let b = cellularPathAvailable, a != b {
            out.append("Cellular data path \(b ? "available" : "lost")")
        }
        if let a = old.cellularLinkQuality, let b = cellularLinkQuality, a != b {
            out.append("Link quality: \(a) → \(b)")
        }
        if let a = old.cellularDataRestricted, let b = cellularDataRestricted, a != b {
            out.append("Cellular data for CellScope \(b ? "disabled" : "enabled")")
        }
        return out
    }
}
