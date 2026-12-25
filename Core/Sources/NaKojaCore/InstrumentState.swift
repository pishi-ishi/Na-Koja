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
    public private(set) var calibration: Calibration
    private var anchor: Fix?
    /// Fixes with a speed from the last `trendWindow` seconds, oldest first.
    private var recent: [Fix] = []
    private var axes: BoatAxes
    private var gravity: Vec?
    /// Bow direction as north, west, up.
    private var bow: Vec?

    /// Speed is compared with its average over this many seconds.
    public static let trendWindow = 10.0

    /// Time constant that takes waves and vibration out of heel and heading.
    static let smoothing = 1.0

    public init(calibration: Calibration = Calibration()) {
        self.calibration = calibration
        axes = Self.axes(for: calibration)
    }

    private static func axes(for c: Calibration) -> BoatAxes {
        c.level.flatMap(Vec.init).flatMap(BoatAxes.init(down:)) ?? .upright
    }

    public mutating func apply(_ record: LogRecord) {
        switch record {
        case .header: break
        case .fix(let f): apply(f)
        case .motion(let m): apply(m)
        case .heading(let h): heading = h
        case .event(let e): if e.type == Event.stop { isStopped = true }
        case .calibration(let c):
            calibration = c
            axes = Self.axes(for: c)
            bow = nil
        }
    }

    private mutating func apply(_ m: Motion) {
        let dt = motion.map { m.t - $0.t } ?? .infinity
        motion = m
        motionCount += 1
        guard let g = Vec(m.g) else { return }
        // After a gap, start afresh instead of blending with an old reading.
        let weight = (0...2).contains(dt) ? 1 - exp(-dt / Self.smoothing) : 1
        func blend(_ old: Vec?, _ new: Vec) -> Vec { old.map { $0 + (new - $0) * weight } ?? new }
        gravity = blend(gravity, g)
        // The attitude must agree with gravity; if not, show no heading rather than a wrong one.
        if let q = m.q, q.count == 4, g.rotated(by: q).z < -0.9 {
            bow = blend(bow, axes.forward.rotated(by: q))
        } else {
            bow = nil
        }
    }

    private mutating func apply(_ f: Fix) {
        fix = f
        fixCount += 1
        // After lost GPS the old speeds say nothing about the present.
        if let last = recent.last, f.t - last.t > Self.staleAfter { recent = [] }
        if f.sog != nil { recent.append(f) }
        recent.removeAll { f.t - $0.t > Self.trendWindow }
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

    /// Knots gained (positive) or lost against the average of the previous ten seconds.
    /// Nil until there are five seconds to compare with.
    public func sogTrendKnots(at now: Double) -> Double? {
        guard let fix = currentFix(at: now), let sog = fix.sog,
              let first = recent.first, fix.t - first.t >= Self.trendWindow / 2 else { return nil }
        let earlier = recent.dropLast().compactMap(\.sog)
        return (sog - earlier.reduce(0, +) / Double(earlier.count)) * Units.knotsPerMps
    }

    public func cog(at now: Double) -> Double? { currentFix(at: now)?.cog }

    public func isMotionLive(at now: Double) -> Bool {
        motion.map { now - $0.t <= Self.staleAfter } ?? false
    }

    /// Degrees, positive to starboard.
    public func heel(at now: Double) -> Double? {
        guard isMotionLive(at: now), let gravity else { return nil }
        return atan2(gravity.dot(axes.starboard), gravity.dot(axes.down)) * Angle.degrees
    }

    /// Degrees, positive bow up.
    public func pitch(at now: Double) -> Double? {
        guard isMotionLive(at: now), let g = gravity?.unit else { return nil }
        return -asin(min(1, max(-1, g.dot(axes.forward)))) * Angle.degrees
    }

    /// Where the bow points, relative to magnetic north.
    public func headingMagnetic(at now: Double) -> Double? {
        guard isMotionLive(at: now), let bow else { return nil }
        return Angle.normalized(atan2(-bow.y, bow.x) * Angle.degrees + calibration.headingOffset)
    }

    /// Nil until the phone has worked out the local magnetic variation.
    public func headingTrue(at now: Double) -> Double? {
        guard let m = headingMagnetic(at: now), let variation else { return nil }
        return Angle.normalized(m + variation)
    }

    /// True minus magnetic north, degrees.
    public var variation: Double? { heading.flatMap { h in h.tru.map { Angle.difference(h.mag, $0) } } }

    public func cogMagnetic(at now: Double) -> Double? {
        guard let cog = cog(at: now), let variation else { return nil }
        return Angle.normalized(cog - variation)
    }

    /// Compass offset that would make heading equal COG. Only right when moving straight
    /// ahead with no leeway or current, so it needs a definite speed.
    public func headingOffsetMatchingCOG(at now: Double) -> Double? {
        guard let sog = sogKnots(at: now), sog >= 2, let cog = cog(at: now), let heading = headingTrue(at: now) else { return nil }
        return Angle.difference(0, calibration.headingOffset + Angle.difference(heading, cog))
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
