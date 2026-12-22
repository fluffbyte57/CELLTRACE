import CryptoKit
import Foundation
import Network
import Observation

/// Talks to CellScope Link on the user's Android phone over the same Wi-Fi, encrypted with the pairing code.
/// Runs only while its screen is open, because iOS does not let apps search for devices in the background.
@MainActor
@Observable
final class AndroidLink {
    enum Status: Equatable { case off, searching, connected, blocked, unreachable }
    private(set) var status = Status.off
    private(set) var lastAnswer: Date?

    @ObservationIgnored var onReport: ((String) -> Void)?
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var endpoints: [NWEndpoint] = []
    @ObservationIgnored private var good: NWEndpoint?
    @ObservationIgnored private var key: SymmetricKey?
    @ObservationIgnored private var loop: Task<Void, Never>?

    func start(code: String) {
        stop()
        status = .searching
        let b = NWBrowser(for: .bonjour(type: "_cellscope-link._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.map(\.endpoint)
            Task { @MainActor in self?.endpoints = found }
        }
        b.stateUpdateHandler = { [weak self] state in
            // Browsing waits when the Local Network permission is refused.
            var blocked = false
            if case .waiting = state { blocked = true }
            if case .failed = state { blocked = true }
            let isBlocked = blocked
            Task { @MainActor in
                guard let self, self.status != .off else { return }
                if isBlocked { self.status = .blocked } else if self.status == .blocked { self.status = .searching }
            }
        }
        b.start(queue: .main)
        browser = b
        loop = Task { [weak self] in
            let derived = await Task.detached(priority: .userInitiated) { try? LinkCrypto.key(code: code) }.value
            self?.key = derived
            while !Task.isCancelled {
                if let text = await self?.send("report"), !Task.isCancelled { self?.onReport?(text) }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        browser?.cancel()
        browser = nil
        (endpoints, good, key, lastAnswer, status) = ([], nil, nil, nil, .off)
    }

    /// Asks each phone found until one proves that it has the code. Returns nil when none does.
    @discardableResult
    func send(_ command: String) async -> String? {
        let patience = ["logs", "details"].contains(command) ? 45.0 : 20
        guard let key else { return nil }
        let candidates = good.map { [$0] } ?? endpoints
        for e in candidates {
            if let text = try? await Self.exchange(e, key: key, command: command, patience: patience) {
                guard status != .off else { return nil }
                (good, status, lastAnswer) = (e, .connected, .now)
                return text
            }
        }
        good = nil
        if status != .off, status != .blocked { status = candidates.isEmpty ? .searching : .unreachable }
        return nil
    }

    private nonisolated static func exchange(_ endpoint: NWEndpoint, key: SymmetricKey, command: String, patience: Double) async throws -> String {
        let c = NWConnection(to: endpoint, using: .tcp)
        // Cancelling makes any pending read fail, which ends the wait below.
        let timeout = Task { try await Task.sleep(for: .seconds(patience)); c.cancel() }
        defer { timeout.cancel(); c.cancel() }
        c.start(queue: .global(qos: .userInitiated))
        let hello = try await read(c, LinkCrypto.hello)
        let ask = try LinkCrypto.ask(command, key: key, hello: hello)
        try await write(c, withUnsafeBytes(of: UInt32(ask.count).bigEndian) { Data($0) } + ask)
        let size = try await read(c, 4).reduce(0) { $0 << 8 | Int($1) }
        guard size > 0, size <= LinkCrypto.limit else { throw URLError(.cannotParseResponse) }
        return try LinkCrypto.answer(try await read(c, size), key: key, hello: hello, ask: ask)
    }

    private nonisolated static func read(_ c: NWConnection, _ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { k in
            c.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count { k.resume(returning: data) } else { k.resume(throwing: error ?? NWError.posix(.ECONNRESET)) }
            }
        }
    }

    private nonisolated static func write(_ c: NWConnection, _ data: Data) async throws {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            c.send(content: data, completion: .contentProcessed { e in if let e { k.resume(throwing: e) } else { k.resume() } })
        }
    }
}
