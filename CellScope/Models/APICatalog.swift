import Foundation

/// What third-party apps can and cannot read, and the best legitimate alternative.
struct APICapability: Identifiable {
    enum Access: String {
        case available = "Available"
        case viaShortcuts = "Through Shortcuts"
        case restricted = "Restricted by iOS"
        case notExposed = "Not exposed"
        case optIn = "Not collected"
    }

    let name: String
    let access: Access
    let source: String
    let detail: String
    var id: String { name }

    static let groups: [(title: String, items: [APICapability])] = [
        ("Readable", [
            .init(name: "Radio access technology", access: .available, source: "CTTelephonyNetworkInfo.serviceCurrentRadioAccessTechnology",
                  detail: "Per service: 5G SA, 5G NSA, LTE, UMTS, GSM, CDMA. LTE-Advanced is not distinguished."),
            .init(name: "Active data service", access: .available, source: "CTTelephonyNetworkInfo.dataServiceIdentifier",
                  detail: "An opaque key showing which line carries data. It does not identify the SIM or subscriber."),
            .init(name: "Cellular data path", access: .available, source: "Network.framework path monitor",
                  detail: "Whether a cellular route exists, and whether it is expensive or in Low Data Mode."),
            .init(name: "Link quality", access: .available, source: "nw_path_get_link_quality (iOS 26+)",
                  detail: "A coarse grade: minimal, moderate or good. Apple defines it as expected link capability, not signal strength in dBm."),
            .init(name: "Signal bars, daily histogram", access: .available, source: "MetricKit MXCellularConditionMetric",
                  detail: "Time spent at each bar level over the past day. Delivered at most once every 24 hours, with no location or live value."),
            .init(name: "Signal bars, live", access: .viaShortcuts, source: "Shortcuts: Get Network Details",
                  detail: "Your own shortcut can read bars, carrier name, country code and roaming, and pass them to CellScope. Bars only, not dBm."),
            .init(name: "Phone movement and orientation", access: .available, source: "ARKit world tracking",
                  detail: "Used with Bluetooth strength to estimate direction, because Bluetooth gives apps no angle. Uses the camera; no picture is kept."),
            .init(name: "Bluetooth signal strength", access: .available, source: "CBCentralManager",
                  detail: "RSSI of advertising devices, used for a rough distance. iOS 27 adds Channel Sounding, a true distance measurement, for iPhone 17 and later with a compatible paired accessory. CellScope does not use it yet."),
            .init(name: "Distance to another iPhone", access: .available, source: "Nearby Interaction (iPhone 11+, not SE or e models)",
                  detail: "Ultra Wideband time of flight between two phones that both agree. Cell towers do not take part in this."),
            .init(name: "App cellular permission", access: .available, source: "CTCellularData.restrictedState",
                  detail: "Whether you have allowed this app to use cellular data."),
        ]),
        ("Withheld", [
            .init(name: "Carrier name, MCC, MNC", access: .restricted, source: "CTCarrier (deprecated in iOS 16, no replacement)",
                  detail: "Since iOS 16.4 the API returns placeholders such as “--” and 65535. You can type your own carrier label, or pass the name in with a shortcut."),
            .init(name: "SIM presence", access: .restricted, source: "CTSubscriber.isSIMInserted (iOS 18+)",
                  detail: "Needs an entitlement intended for carrier apps. That entitlement covers SIM tokens and eSIM setup, not signal or cell data."),
            .init(name: "Your phone number", access: .notExposed, source: "No public API",
                  detail: "iOS has no public API for the device's own number. You can store one manually on this phone."),
            .init(name: "Registration state, roaming", access: .notExposed, source: "No public API",
                  detail: "Registration can only be inferred from a reported radio technology."),
        ]),
        ("Cell and radio measurements", [
            .init(name: "Cell ID, eNodeB / gNodeB ID, TAC", access: .notExposed, source: "No public API",
                  detail: "Apple's Field Test screen (dial *3001#12345#) may show these. You can type them into an observation or read them from a screenshot."),
            .init(name: "PCI, band, ARFCN", access: .notExposed, source: "No public API", detail: "Field Test only."),
            .init(name: "RSRP, RSRQ, SINR", access: .notExposed, source: "No public API", detail: "Field Test only. Link quality is the nearest readable value."),
            .init(name: "Neighbouring cells, timing advance", access: .notExposed, source: "No public API",
                  detail: "Without several cells and a range or angle to each, positioning from cell measurements cannot be computed in an app."),
            .init(name: "Tower coordinates", access: .notExposed, source: "No public API",
                  detail: "Import a public dataset instead. Those positions are independent of what your phone is using."),
        ]),
        ("Deliberately not attempted", [
            .init(name: "IMSI, IMEI, ICCID, SIM keys", access: .optIn, source: "Private or impossible",
                  detail: "Protected identifiers. CellScope never tries to read them."),
        ]),
    ]
}
