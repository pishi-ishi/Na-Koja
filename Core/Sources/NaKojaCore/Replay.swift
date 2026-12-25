import Foundation

/// Feeds a recording back through `InstrumentState` as if it were live.
public struct Replay: Sendable {
    public let startedAt: Double
    public let duration: Double
    /// Seconds since the start of the recording.
    public private(set) var position = 0.0
    public private(set) var state = InstrumentState()
    private let records: [LogRecord]
    private var next = 0

    public init(_ session: Session) {
        records = session.records.sorted { $0.arrival < $1.arrival }
        startedAt = session.header.startedAt
        duration = max(0, (records.last?.arrival ?? startedAt) - startedAt)
    }

    /// The recording's clock, to pass to `InstrumentState` readings.
    public var now: Double { startedAt + position }
    public var isFinished: Bool { position >= duration }

    public mutating func seek(to target: Double) {
        let target = min(max(0, target), duration)
        if target < position { state = InstrumentState(); next = 0 }
        position = target
        while next < records.count, records[next].arrival <= now {
            state.apply(records[next])
            next += 1
        }
    }
}
