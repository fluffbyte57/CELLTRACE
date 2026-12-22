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

    static let shortcutSessionName = "Shortcuts readings", fieldTestSessionName = "Field Test readings"

    /// Stores a reading from the user's shortcut.
    func log(_ reading: ShortcutReading) throws {
        try keep(.shortcut, in: Self.shortcutSessionName) { $0.changeSummary = reading.summary; $0.shortcut = reading }
    }

    /// Stores a Field Test reading, with a position the caller already has if there is one.
    func log(_ reading: FieldTestReading, at fix: LocationFix?) throws {
        try keep(.fieldTest, in: Self.fieldTestSessionName) { $0.fieldTest = reading; if let fix { $0.apply(fix) } }
    }

    /// Adds to the current recording, or to a standing session when nothing is being recorded.
    private func keep(_ trigger: ObservationTrigger, in name: String, _ fill: (inout ObservationRecord) -> Void) throws {
        cellular.refresh()
        let now = Date.now, target: RecordingSession
        if let session { target = session }
        else if let old = try context.fetch(FetchDescriptor<RecordingSession>(predicate: #Predicate { $0.name == name })).first { target = old }
        else {
            target = RecordingSession(name: name, startedAt: now, heartbeat: policy.heartbeat)
            context.insert(target)
        }
        var r = makeRecord(trigger, in: target)
        fill(&r)
        context.insert(try NetworkObservation(record: r, session: target))
        if session == nil { target.endedAt = now } else {
            count += 1
            lastRecorded = r.timestamp
            last = .init(time: r.timestamp, point: r.point ?? last?.point)
        }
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
                        fieldTest: FieldTestReading? = nil, evenIfPaused: Bool = false) {
        guard let session, state == .recording || (evenIfPaused && state == .paused) else { return }
        var r = makeRecord(trigger, in: session)
        r.changeSummary = change
        r.fieldTest = fieldTest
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
            r.apply(f)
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

private extension ObservationRecord {
    mutating func apply(_ f: LocationFix) {
        latitude = f.point.latitude
        longitude = f.point.longitude
        horizontalAccuracy = f.horizontalAccuracy
        altitude = f.altitude
        verticalAccuracy = f.verticalAccuracy
        speed = f.speed
        course = f.course
        locationTimestamp = f.timestamp
        locationIsSimulated = f.isSimulated
    }
}
