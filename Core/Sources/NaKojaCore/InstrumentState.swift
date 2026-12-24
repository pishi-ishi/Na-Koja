import Foundation

public enum GPSStatus: Equatable, Sendable { case none, stale, poor, good }

/// Turns the record stream into readings. Live recording and replay both use this type,
/// so whatever is tested in replay is what runs on the water.
public struct InstrumentState: Equatable, Sendable {
    /// A reading older than this is hidden rather than shown as if it were current.
    public static let staleAfter = 3.0
    public static let goodAccuracy = 10.0
    /// Movement below this is treated as GPS jitter, so a moored boat logs no distance.
    static let minimumStep = 5.0

    public private(set) var fix: Fix?
    public private(set) var motion: Motion?
    public private(set) var heading: Heading?
    public private(set) var distance = 0.0
    public private(set) var maxSog = 0.0
    public private(set) var fixCount = 0
    public private(set) var motionCount = 0
    public private(set) var isStopped = false
    private var anchor: Fix?

    public init() {}

    public mutating func apply(_ record: LogRecord) {
        switch record {
        case .header: break
        case .fix(let f): apply(f)
        case .motion(let m): motion = m; motionCount += 1
        case .heading(let h): heading = h
        case .event(let e): if e.type == Event.stop { isStopped = true }
        }
    }

    private mutating func apply(_ f: Fix) {
        fix = f
        fixCount += 1
        guard f.hAcc <= 20 else { return }
        if let sog = f.sog, (f.sogAcc ?? 0) <= 1 { maxSog = max(maxSog, sog) }
        guard let a = anchor else { anchor = f; return }
        let step = Geo.distance(a.lat, a.lon, f.lat, f.lon)
        if step >= Self.minimumStep { distance += step; anchor = f }
    }

    public func gpsStatus(at now: Double) -> GPSStatus {
        guard let fix else { return .none }
        if now - fix.rx > Self.staleAfter { return .stale }
        return fix.hAcc <= Self.goodAccuracy ? .good : .poor
    }

    public func sogKnots(at now: Double) -> Double? {
        currentFix(at: now)?.sog.map { $0 * Units.knotsPerMps }
    }

    public func cog(at now: Double) -> Double? { currentFix(at: now)?.cog }

    public func isMotionLive(at now: Double) -> Bool {
        motion.map { now - $0.t <= Self.staleAfter } ?? false
    }

    private func currentFix(at now: Double) -> Fix? {
        fix.flatMap { now - $0.rx <= Self.staleAfter ? $0 : nil }
    }
}

/// Rejects fixes that would corrupt a track: invalid ones, cached ones from before
/// the recording began, and duplicates or out-of-order deliveries.
public struct FixGate: Sendable {
    private let startedAt: Double
    private var lastTime = -Double.infinity

    public init(startedAt: Double) { self.startedAt = startedAt }

    public mutating func accepts(_ f: Fix) -> Bool {
        guard f.hAcc >= 0, (-90...90).contains(f.lat), (-180...180).contains(f.lon),
              f.t >= startedAt - 1, f.t > lastTime else { return false }
        lastTime = f.t
        return true
    }
}
