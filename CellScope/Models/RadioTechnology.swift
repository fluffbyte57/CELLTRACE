import Foundation

/// Decodes the public `CTRadioAccessTechnology…` constants. Unknown strings are kept, never guessed.
struct RadioTechnology: Hashable, Sendable {
    enum Generation: String, CaseIterable, Sendable {
        case g5 = "5G", g4 = "LTE", g3 = "3G", g2 = "2G", unknown = "Other"
    }

    let rawValue: String
    let name: String
    let generation: Generation
    let detail: String

    init(rawValue: String) {
        self.rawValue = rawValue
        let key = rawValue.replacingOccurrences(of: "CTRadioAccessTechnology", with: "")
        let entry: (String, Generation, String)
        switch key {
        case "NR": entry = ("5G NR (SA)", .g5, "Standalone 5G: NR radio connected to a 5G core.")
        case "NRNSA": entry = ("5G NR (NSA)", .g5, "Non-standalone 5G: an NR carrier added to an LTE anchor cell.")
        case "LTE": entry = ("LTE", .g4, "4G LTE. iOS does not say whether carrier aggregation (LTE-Advanced) is active.")
        case "WCDMA": entry = ("UMTS (WCDMA)", .g3, "3G UMTS.")
        case "HSDPA": entry = ("UMTS (HSDPA)", .g3, "3G with high-speed downlink.")
        case "HSUPA": entry = ("UMTS (HSUPA)", .g3, "3G with high-speed uplink.")
        case "CDMA1x": entry = ("CDMA2000 1x", .g2, "CDMA2000 1xRTT.")
        case "CDMAEVDORev0": entry = ("EV-DO Rev. 0", .g3, "CDMA2000 packet data.")
        case "CDMAEVDORevA": entry = ("EV-DO Rev. A", .g3, "CDMA2000 packet data.")
        case "CDMAEVDORevB": entry = ("EV-DO Rev. B", .g3, "CDMA2000 packet data.")
        case "eHRPD": entry = ("eHRPD", .g3, "CDMA2000 packet data bridged to an LTE core.")
        case "Edge": entry = ("GSM (EDGE)", .g2, "2G GSM with enhanced data rates.")
        case "GPRS": entry = ("GSM (GPRS)", .g2, "2G GSM packet data.")
        default: entry = (key.isEmpty ? "Unrecognised" : key, .unknown, "Not recognised by this version of CellScope; shown exactly as iOS reported it.")
        }
        (name, generation, detail) = entry
    }
}
