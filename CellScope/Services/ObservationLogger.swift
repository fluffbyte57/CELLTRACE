import Foundation
import Observation
import SwiftData

/// Turns network changes, movement and a slow heartbeat into stored observations.
@MainActor
@Observable
final class ObservationLogger {
    enum State { case idle, recording, paused }

    private(set) var state = State.idle
    private(set) var session: RecordingSession?
    private(set) var count = 0
    private(set) var lastRecorded: Date?
    private(set) var errorMessage: String?

    var policy: SamplingPolicy { didSet { Preferences.policy = policy } }
    var recordsInBackground: Bool {
        didSet { Preferences.recordsInBackground = recordsInBackground; location.allowsBackground = recordsInBackground }
    }

    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let cellular: CellularMonitor
    @ObservationIgnored private let location: LocationMonitor
    @ObservationIgnored private var last: SamplingPolicy.Last?
    @ObservationIgnored private var heartbeatTask: Task<Void, Never>?

    init(context: ModelContext, cellular: CellularMonitor, location: LocationMonitor) {
        self.context = context
        self.cellular = cellular
        self.location = location
        policy = Preferences.policy
        recordsInBackground = Preferences.recordsInBackground
        location.allowsBackground = recordsInBackground
        cellular.onChange = { [weak self] in self?.record(.networkChange, change: $0) }
        location.onFix = { [weak self] in self?.handle($0) }
        closeInterruptedSessions()
    }

    func start(name: String? = nil) {
        guard state == .idle else { return }
        let now = Date.now
        let new = RecordingSession(name: name ?? "Session " + now.formatted(date: .abbreviated, time: .shortened), startedAt: now, heartbeat: policy.heartbeat)
        context.insert(new)
        session = new
        count = 0
        last = nil
        errorMessage = nil
        state = .recording
        location.isRecording = true
        cellular.refresh()
        record(.sessionStart)
        startHeartbeat()
    }

    func pause() {
        guard state == .recording else { return }
        state = .paused
        heartbeatTask?.cancel()
        location.isRecording = false
    }

    func resume() {
        guard state == .paused else { return }
        state = .recording
        location.isRecording = true
        cellular.refresh()
        record(.resumed)
        startHeartbeat()
    }

    func stop() {
        guard state != .idle else { return }
        heartbeatTask?.cancel()
        location.isRecording = false
        session?.endedAt = .now
        save()
        session = nil
        state = .idle
    }

    /// Records on demand. Works while paused, so a Field Test reading can be typed in without rushing.
    func mark(note: String?, fieldTest: FieldTestReading?) {
        record(fieldTest == nil ? .manual : .fieldTest, note: note, fieldTest: fieldTest, evenIfPaused: true)
    }

    static let shortcutSessionName = "Shortcuts readings"

    /// Stores a reading from the user's shortcut, in the current recording or in a session kept for them.
    func log(_ reading: ShortcutReading) throws {
        cellular.refresh()
        if state != .idle {
            record(.shortcut, change: reading.summary, shortcut: reading, evenIfPaused: true)
            if let errorMessage { throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: errorMessage]) }
            return
        }
        let name = Self.shortcutSessionName, now = Date.now
        let target: RecordingSession
        if let old = try context.fetch(FetchDescriptor<RecordingSession>(predicate: #Predicate { $0.name == name })).first {
            target = old
        } else {
            target = RecordingSession(name: name, startedAt: now, heartbeat: policy.heartbeat)
            context.insert(target)
        }
        target.endedAt = now
        var r = makeRecord(.shortcut, in: target)
        r.changeSummary = reading.summary
        r.shortcut = reading
        context.insert(try NetworkObservation(record: r, session: target))
        try context.save()
    }

    func delete(_ target: RecordingSession) {
        if target.id == session?.id { stop() }
        context.delete(target)
        save()
    }

    // MARK: - Recording

    private func handle(_ fix: LocationFix) {
        guard state == .recording,
              policy.shouldRecordMovement(to: fix.point, accuracy: fix.horizontalAccuracy, at: .now, last: last) else { return }
        record(.movement)
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                // Sleep only until the next heartbeat could be due, counted from the last observation.
                let due = (last?.time ?? .now).addingTimeInterval(policy.heartbeat)
                try? await Task.sleep(for: .seconds(max(1, due.timeIntervalSinceNow)), tolerance: .seconds(2))
                if !Task.isCancelled, state == .recording, policy.shouldRecordHeartbeat(at: .now, last: last) { record(.heartbeat) }
            }
        }
    }

    private func record(_ trigger: ObservationTrigger, change: String? = nil, note: String? = nil,
                        fieldTest: FieldTestReading? = nil, shortcut: ShortcutReading? = nil, evenIfPaused: Bool = false) {
        guard let session, state == .recording || (evenIfPaused && state == .paused) else { return }
        var r = makeRecord(trigger, in: session)
        r.changeSummary = change
        r.fieldTest = fieldTest
        r.shortcut = shortcut
        r.note = note
        do {
            context.insert(try NetworkObservation(record: r, session: session))
            count += 1
            lastRecorded = r.timestamp
            // Without a fix, keep the previous reference point so the next fix still counts as movement.
            last = .init(time: r.timestamp, point: r.point ?? last?.point)
            save()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func makeRecord(_ trigger: ObservationTrigger, in session: RecordingSession) -> ObservationRecord {
        var r = ObservationRecord(sessionID: session.id, timestamp: .now, trigger: trigger)
        r.apply(cellular.snapshot, carrierLabel: Preferences.carrierLabel)
        // The latest fix is stored with its own timestamp, so an old position is never passed off as current.
        // After ten minutes it says too little about where the phone is, so it is left out.
        if let f = location.fix, r.timestamp.timeIntervalSince(f.timestamp) < 600 {
            r.latitude = f.point.latitude
            r.longitude = f.point.longitude
            r.horizontalAccuracy = f.horizontalAccuracy
            r.altitude = f.altitude
            r.verticalAccuracy = f.verticalAccuracy
            r.speed = f.speed
            r.course = f.course
            r.locationTimestamp = f.timestamp
            r.locationIsSimulated = f.isSimulated
        }
        return r
    }

    private func save() {
        do { try context.save(); errorMessage = nil } catch { errorMessage = "Could not save: \(error.localizedDescription)" }
    }

    /// Sessions still open at launch were cut off by termination. Close them at their last observation.
    private func closeInterruptedSessions() {
        let open = (try? context.fetch(FetchDescriptor<RecordingSession>(predicate: #Predicate { $0.endedAt == nil }))) ?? []
        guard !open.isEmpty else { return }
        for s in open {
            s.endedAt = s.observations.map(\.timestamp).max() ?? s.startedAt
            s.wasInterrupted = true
        }
        save()
    }
}
