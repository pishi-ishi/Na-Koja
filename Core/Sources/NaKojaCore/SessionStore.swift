import Foundation

/// What the race list shows. Cached beside the recording; rebuilt from it if missing.
public struct SessionSummary: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var startedAt: Double
    public var duration: Double
    public var distance: Double
    public var maxSog: Double
    public var fixCount: Int
    /// False when the app died before Stop was pressed. The data is still usable.
    public var endedCleanly: Bool

    public init(session: Session) {
        var state = InstrumentState()
        session.records.forEach { state.apply($0) }
        id = session.header.id
        name = session.header.name
        startedAt = session.header.startedAt
        duration = max(0, (session.records.map(\.arrival).max() ?? startedAt) - startedAt)
        distance = state.distance
        maxSog = state.maxSog
        fixCount = state.fixCount
        endedCleanly = state.isStopped
    }
}

/// Recordings on disk: `<id>.nkj` plus a `<id>.summary.json` cache holding the current name.
public struct SessionStore: Sendable {
    public let directory: URL

    public init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func recordingURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).nkj") }
    private func summaryURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).summary.json") }

    /// Newest first. Pass the id being recorded as `excluding`, since it is still growing.
    public func list(excluding active: UUID? = nil) throws -> [SessionSummary] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "nkj" }
            .compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }
            .filter { $0 != active }
            .compactMap { try? summary($0) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    public func summary(_ id: UUID) throws -> SessionSummary {
        if let data = try? Data(contentsOf: summaryURL(id)),
           let cached = try? JSONDecoder().decode(SessionSummary.self, from: data) { return cached }
        let fresh = SessionSummary(session: try Session(contentsOf: recordingURL(id)))
        try save(fresh)
        return fresh
    }

    /// The recording, carrying its current name.
    public func load(_ id: UUID) throws -> Session {
        var session = try Session(contentsOf: recordingURL(id))
        session.header.name = try summary(id).name
        return session
    }

    public func rename(_ id: UUID, to name: String) throws {
        var s = try summary(id)
        s.name = name
        try save(s)
    }

    public func delete(_ id: UUID) throws {
        try FileManager.default.removeItem(at: recordingURL(id))
        try? FileManager.default.removeItem(at: summaryURL(id))
    }

    /// Stores a complete session at once. Used for demo recordings.
    public func add(_ session: Session) throws {
        let writer = try SessionWriter(url: recordingURL(session.header.id), header: session.header)
        for r in session.records { try writer.append(r) }
        try writer.close()
    }

    private func save(_ s: SessionSummary) throws {
        try JSONEncoder().encode(s).write(to: summaryURL(s.id), options: .atomic)
    }
}
