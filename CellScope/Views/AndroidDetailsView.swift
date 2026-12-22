import SwiftUI

/// Everything CellScope Link says about the Android phone. Read on request and not stored.
struct AndroidDetailsView: View {
    fileprivate struct Row: Identifiable { let id: Int; let name: String?; let value: String }
    fileprivate struct Part: Identifiable { let id: Int; let title: String; var rows: [Row] }

    let link: AndroidLink
    @State private var text: String?
    @State private var parts: [Part] = []
    @State private var isLoading = true
    @State private var share: ExportedFile?
    @State private var failure: String?

    var body: some View {
        List {
            if let failure { Text(failure).font(.footnote).foregroundStyle(Theme.critical) }
            ForEach(parts) { part in
                Section(part.title) {
                    ForEach(part.rows) { DetailRow(name: $0.name, value: $0.value) }
                }
            }
            if !parts.isEmpty { Note("Sent just now by the phone itself. CellScope does not save it.").listRowBackground(Color.clear) }
        }
        .scrollContentBackground(.hidden).background(Theme.background)
        .overlay { AnswerStatus(isLoading: isLoading && parts.isEmpty, failed: text == nil, isEmpty: parts.isEmpty, emptyTitle: "No details were sent") }
        .navigationTitle("Phone details").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { shareText() } label: { Label("Share", systemImage: "square.and.arrow.up") }.disabled(parts.isEmpty)
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .sheet(item: $share) { ShareSheet(url: $0.url) }
        .onDisappear { AnswerFile.clear() }
    }

    private func load() async {
        isLoading = true
        let answer = await link.answer(to: "details", example: AndroidExample.details)
        guard !Task.isCancelled else { return }
        isLoading = false
        failure = nil
        if let answer {
            text = answer
            parts = Self.parse(answer)
        } else if parts.isEmpty { text = nil } else { failure = AnswerStatus.noAnswer + " Showing the earlier answer." }
    }

    private func shareText() {
        do { share = ExportedFile(url: try AnswerFile.write(text ?? "", name: "details")) }
        catch { failure = error.localizedDescription }
    }

    /// "# Title" starts a section and "key: value" is a row. Anything else is shown as it came.
    private static func parse(_ text: String) -> [Part] {
        var parts: [Part] = [], number = 0
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            number += 1
            if line.hasPrefix("#") {
                let title = line.drop { $0 == "#" || $0 == " " }
                parts.append(Part(id: number, title: String(title), rows: []))
                continue
            }
            if parts.isEmpty { parts.append(Part(id: 0, title: "General", rows: [])) }
            var row = Row(id: number, name: nil, value: line)
            if let colon = line.range(of: ": ") {
                let value = line[colon.upperBound...].trimmingCharacters(in: .whitespaces)
                row = Row(id: number, name: String(line[..<colon.lowerBound]), value: value)
            }
            parts[parts.count - 1].rows.append(row)
        }
        return parts.filter { !$0.rows.isEmpty }
    }
}

private struct DetailRow: View {
    let name: String?
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let name { Text(name).font(.footnote).foregroundStyle(Theme.secondary) }
            Text(value).font(.subheadline).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The Android phone's logs. Read on request and not stored.
struct AndroidLogsView: View {
    fileprivate struct Line: Identifiable, Sendable { let id: Int; let text: String }

    let link: AndroidLink
    @State private var text: String?
    @State private var lines: [Line] = []
    @State private var search = ""
    @State private var isLoading = true
    @State private var share: ExportedFile?
    @State private var failure: String?

    private var shown: [Line] {
        guard !search.isEmpty else { return lines }
        return lines.filter { $0.text.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        ScrollViewReader { proxy in
            content(shown)
                .overlay(alignment: .bottomTrailing) { jump(proxy) }
        }
        .background(Theme.background)
        .overlay { AnswerStatus(isLoading: isLoading && lines.isEmpty, failed: text == nil, isEmpty: lines.isEmpty, emptyTitle: "No log lines were sent") }
        .overlay { if !lines.isEmpty, shown.isEmpty { ContentUnavailableView.search(text: search) } }
        .safeAreaInset(edge: .bottom) { footer }
        .searchable(text: $search, prompt: "Search logs")
        .autocorrectionDisabled().textInputAutocapitalization(.never)
        .navigationTitle("Phone logs").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { Task { await load() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }.disabled(isLoading)
                Button { shareText() } label: { Label("Share", systemImage: "square.and.arrow.up") }.disabled(lines.isEmpty)
            }
        }
        .task { await load() }
        .sheet(item: $share) { ShareSheet(url: $0.url) }
        .onDisappear { AnswerFile.clear() }
    }

    private func content(_ shown: [Line]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 3) {
                ForEach(shown) { line in
                    Text(line.text).font(.caption2.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
        }
        .defaultScrollAnchor(.bottom)
    }

    @ViewBuilder private func jump(_ proxy: ScrollViewProxy) -> some View {
        if let last = shown.last?.id {
            Button { withAnimation { proxy.scrollTo(last, anchor: .bottom) } } label: {
                Image(systemName: "arrow.down.to.line").font(.headline).padding(12).background(Theme.panel, in: Circle())
            }
            .padding(14)
            .accessibilityLabel("Jump to the newest line")
        }
    }

    @ViewBuilder private var footer: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if let failure { Text(failure).font(.footnote).foregroundStyle(Theme.critical) }
                Note("\(shown.count.formatted()) lines. Logs can hold private data, so read them before sharing.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Theme.panel.opacity(0.95))
        }
    }

    private func load() async {
        isLoading = true
        let answer = await link.answer(to: "logs", example: AndroidExample.logs)
        guard !Task.isCancelled else { return }
        failure = nil
        if let answer {
            // Logs can be long, so they are split away from the main thread.
            let split = await Task.detached(priority: .userInitiated) { () -> [Line] in
                let rows = answer.split(whereSeparator: \.isNewline)
                return rows.enumerated().map { Line(id: $0.offset, text: String($0.element)) }
            }.value
            text = answer
            lines = split
        } else if lines.isEmpty { text = nil } else { failure = AnswerStatus.noAnswer + " Showing the earlier logs." }
        isLoading = false
    }

    private func shareText() {
        do { share = ExportedFile(url: try AnswerFile.write(text ?? "", name: "logs")) }
        catch { failure = error.localizedDescription }
    }
}

private struct AnswerStatus: View {
    static let noAnswer = "No answer. Keep both phones on the same Wi-Fi."
    let isLoading: Bool
    let failed: Bool
    let isEmpty: Bool
    let emptyTitle: String

    var body: some View {
        if isLoading { ProgressView("Asking the phone") }
        else if failed { ContentUnavailableView("No answer", systemImage: "wifi.exclamationmark", description: Text("Keep both phones on the same Wi-Fi.")) }
        else if isEmpty { ContentUnavailableView(emptyTitle, systemImage: "doc.text") }
    }
}

/// The one file made for the share sheet. It is removed when the next is made and when the screen closes.
private enum AnswerFile {
    private static let folder = FileManager.default.temporaryDirectory.appending(path: "android-share", directoryHint: .isDirectory)

    static func clear() { try? FileManager.default.removeItem(at: folder) }

    static func write(_ text: String, name: String) throws -> URL {
        clear()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let day = Date.now.formatted(.iso8601.year().month().day())
        let url = folder.appending(path: "Android-\(name)-\(day).txt")
        try Data(text.utf8).write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }
}

private extension AndroidLink {
    /// The link needs a moment to find the phone after a screen opens, so a miss is tried again for a few seconds.
    func answer(to command: String, example: String) async -> String? {
        #if DEBUG
        if DebugLaunch.value("example") != nil { return example }
        #endif
        for attempt in 0..<4 {
            if let text = await send(command) { return text }
            guard attempt < 3 else { break }
            do { try await Task.sleep(for: .seconds(2)) } catch { return nil }
        }
        return nil
    }
}

private enum AndroidExample {
    #if DEBUG
    static let details = """
    # Phone
    model: Simulated Android
    android: 16
    serial number: SIMULATED
    # Battery
    level: 81%
    temperature: 29 °C
    # Wi-Fi
    network: Simulated Wi-Fi
    signal: -52 dBm
    """
    static let logs = (1...60).map { "12-22 02:00:\($0 < 10 ? "0" : "")\($0 % 60) I Simulated: example log line \($0)" }.joined(separator: "\n")
    #else
    static let details = "", logs = ""
    #endif
}
