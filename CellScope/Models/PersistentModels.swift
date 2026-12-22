import Foundation
import SwiftData

@Model
final class RecordingSession {
    @Attribute(.unique) var id: UUID
    var name: String
    var startedAt: Date
    var endedAt: Date?
    /// Set when the app was terminated before the session was stopped.
    var wasInterrupted: Bool
    var heartbeat: Double
    @Relationship(deleteRule: .cascade, inverse: \NetworkObservation.session) var observations: [NetworkObservation] = []

    init(name: String, startedAt: Date, heartbeat: Double) {
        id = UUID()
        self.name = name
        self.startedAt = startedAt
        self.heartbeat = heartbeat
        wasInterrupted = false
    }

    var exportHeader: SessionExport.Session { .init(id: id, name: name, startedAt: startedAt, endedAt: endedAt) }
}

@Model
final class NetworkObservation {
    @Attribute(.unique) var id: UUID
    var sessionID: UUID
    var timestamp: Date
    var triggerRaw: String
    /// The complete `ObservationRecord`, JSON-encoded, so there is one definition of an observation.
    var payload: Data
    var session: RecordingSession?

    init(record: ObservationRecord, session: RecordingSession) throws {
        id = record.id
        sessionID = record.sessionID
        timestamp = record.timestamp
        triggerRaw = record.trigger.rawValue
        payload = try JSONEncoder().encode(record)
        self.session = session
    }

    var record: ObservationRecord? { try? JSONDecoder().decode(ObservationRecord.self, from: payload) }
}

@Model
final class ReferenceTower {
    @Attribute(.unique) var id: UUID
    var name: String?
    var latitude: Double
    var longitude: Double
    var radio: String?
    var mcc: Int?
    var mnc: Int?
    var areaCode: Int?
    var cellID: Int?
    var pci: Int?
    var range: Double?
    var samples: Int?
    var averageSignal: Double?
    /// Imported file name, or `manualSource`.
    var source: String
    var addedAt: Date

    static let manualSource = "Entered manually"

    init(_ t: TowerRecord, source: String) {
        id = UUID()
        name = t.name
        latitude = t.position.latitude
        longitude = t.position.longitude
        radio = t.radio
        mcc = t.mcc
        mnc = t.mnc
        areaCode = t.areaCode
        cellID = t.cellID
        pci = t.pci
        range = t.range
        samples = t.samples
        averageSignal = t.averageSignal
        self.source = source
        addedAt = .now
    }

    var position: GeoPoint { GeoPoint(latitude: latitude, longitude: longitude) }
    var title: String { name ?? cellID.map { "Cell \($0)" } ?? "Tower" }
}

enum Store {
    /// Everything lives in one folder that is excluded from device and iCloud backups.
    static func makeContainer() throws -> ModelContainer {
        var folder = URL.applicationSupportDirectory.appending(path: "CellScope", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let config = ModelConfiguration(url: folder.appending(path: "observations.store"), cloudKitDatabase: .none)
        return try ModelContainer(for: RecordingSession.self, NetworkObservation.self, ReferenceTower.self, configurations: config)
    }

    /// Loads and decodes a session off the main thread, since long sessions hold thousands of rows.
    static func records(for sessionID: UUID, in container: ModelContainer) async -> [ObservationRecord] {
        await Task.detached(priority: .userInitiated) {
            let descriptor = FetchDescriptor<NetworkObservation>(
                predicate: #Predicate { $0.sessionID == sessionID }, sortBy: [SortDescriptor(\.timestamp)])
            return ((try? ModelContext(container).fetch(descriptor)) ?? []).compactMap(\.record)
        }.value
    }

    static func allRecords(in container: ModelContainer) async -> [ObservationRecord] {
        await Task.detached(priority: .userInitiated) {
            let descriptor = FetchDescriptor<NetworkObservation>(sortBy: [SortDescriptor(\.timestamp)])
            return ((try? ModelContext(container).fetch(descriptor)) ?? []).compactMap(\.record)
        }.value
    }

    static func insert(_ towers: [TowerRecord], source: String, in container: ModelContainer) async throws {
        try await Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            for t in towers { context.insert(ReferenceTower(t, source: source)) }
            try context.save()
        }.value
    }
}
