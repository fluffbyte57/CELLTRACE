import PhotosUI
import SwiftUI

/// Field Test values, typed or read from screenshots. For use inside a Form section.
struct FieldTestEntry: View {
    @Binding var reading: FieldTestReading
    var filter = PHPickerFilter.screenshots
    @State private var photos: [PhotosPickerItem] = []
    @State private var message: String?
    @State private var scanning = false

    var body: some View {
        PhotosPicker(selection: $photos, maxSelectionCount: 6, matching: filter) { Label("Read from screenshots", systemImage: "text.viewfinder") }
            .disabled(scanning)
            .onChange(of: photos) { _, new in if !new.isEmpty { Task { await scan(new) } } }
        if scanning { ProgressView() }
        if let message { Text(message).font(.footnote).foregroundStyle(Theme.secondary) }
        field("Cell ID", $reading.cellID)
        field("TAC", $reading.areaCode)
        field("PCI", $reading.pci)
        field("ARFCN", $reading.arfcn)
        field("RSRP, dBm", $reading.rsrp)
        field("RSRQ, dB", $reading.rsrq)
        field("SINR, dB", $reading.sinr)
        LabeledContent("Band") {
            TextField("such as B66 or n77", text: Binding(get: { reading.band ?? "" }, set: { reading.band = $0.isEmpty ? nil : $0 }))
                .autocorrectionDisabled().multilineTextAlignment(.trailing)
        }
        if let id = reading.cellID, let s = FieldTestReading.splitLTE(cellID: id) {
            Text("If this is an LTE cell: eNodeB \(String(s.eNodeB)), sector \(s.sector)").font(.footnote).foregroundStyle(Theme.secondary)
        }
        ForEach(reading.problems, id: \.self) { Text($0).font(.footnote).foregroundStyle(Theme.critical) }
    }

    private func scan(_ items: [PhotosPickerItem]) async {
        scanning = true
        defer { scanning = false; photos = [] }
        var found = FieldTestReading(), failed = 0
        for item in items {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { failed += 1; continue }
                found.fill(from: try await FieldTestScanner.read(data))
            } catch { failed += 1 }
        }
        if found.isEmpty { message = failed > 0 ? "The screenshot could not be opened." : "No known Field Test values were found. Type them in instead." }
        else {
            // A new scan replaces older values. It keeps ones it did not find only if they fit the same cell.
            if found.canBeSameCell(as: reading) { found.fill(from: reading) }
            reading = found
            message = failed > 0 ? "Some screenshots could not be opened. Check the values below." : "Check the values below against your screenshots."
        }
    }

    private func field(_ label: String, _ value: Binding<Int?>) -> some View {
        LabeledContent(label) {
            TextField("–", value: value, format: .number.grouping(.never)).keyboardType(.numberPad).multilineTextAlignment(.trailing)
        }
    }

    private func field(_ label: String, _ value: Binding<Double?>) -> some View {
        LabeledContent(label) {
            TextField("–", value: value, format: .number.grouping(.never)).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
        }
    }
}

/// iOS does not tell apps the network code, so the user types it.
struct NetworkField: View {
    @Binding var text: String

    var body: some View {
        LabeledContent("Your network code") {
            TextField("311-480 for Verizon", text: $text).keyboardType(.numbersAndPunctuation).autocorrectionDisabled().multilineTextAlignment(.trailing)
        }
        if !text.isEmpty, NetworkCode(text) == nil { Text("Use country and network code, such as 311-480").font(.footnote).foregroundStyle(Theme.critical) }
    }
}
