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
    public private(set) var start: StartSetup
    /// How the boat was placed at the gun.
    public private(set) var startResult: StartResult?
    private var gunJudged = false
    /// The first verdict extrapolates; the next fix from after the gun settles it.
    private var verdictIsProvisional = false
    private var anchor: Fix?
    /// Fixes from the last `trendWindow` seconds, oldest first.
    private var recent: [Fix] = []
    private var axes: BoatAxes
    private var gravity: Vec?
    /// Bow direction as north, west, up.
    private var bow: Vec?

    // iOS works out gravity and attitude from all the sensors together. On a boat that has been seen
    // to fail, 40° out in heel and 150° in heading, while the accelerometer alone stayed right.
    // So its answer is used for quick changes only, and is pulled back to what the sensors say.
    /// Error in iOS's gravity: real accelerations average out to nothing, so what is left is error.
    private var gravityError = Vec(0, 0, 0)
    /// The same over a longer time, to tell a fault from a run of waves.
    private var lastingError = Vec(0, 0, 0)
    /// Compass minus iOS's heading, as a direction (x = cosine, y = sine).
    private var headingError: Vec?
    private var faultSeen: Double?

    static let gravityCorrection = 3.0
    static let headingCorrection = 5.0
    /// In g, about 6°. Good sailing data stays under 0.055.
    static let faultLimit = 0.1

    /// Speed is compared with its average over this many seconds.
    public static let trendWindow = 10.0

    /// Time constant that takes waves and vibration out of heel and heading.
    static let smoothing = 1.0

    /// How far the position relative to the line may be wrong, in metres. Part of the GPS error is
    /// shared with the pings, so half of what the phone reports is used, and never under 2 m.
    public var lineUncertainty: Double { max(2, (fix?.hAcc ?? 0) / 2) }

    /// Times the line has been crossed to the course side with no countdown set, for a beep.
    public private(set) var untimedCrossings = 0
    private var isBehindLine = false

    public init(calibration: Calibration = Calibration(), start: StartSetup = StartSetup()) {
        self.calibration = calibration
        self.start = start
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
        case .start(let s):
            if s.gun != start.gun { startResult = nil; gunJudged = false; verdictIsProvisional = false }
            if s.gun != start.gun || s.line != start.line { isBehindLine = false }
            start = s
        }
        judgeStart(at: record.arrival)
        if case .fix = record { countCrossing(at: record.arrival) }
    }

    private mutating func apply(_ m: Motion) {
        let dt = motion.map { m.t - $0.t } ?? .infinity
        motion = m
        motionCount += 1
        guard var g = Vec(m.g) else { return }
        let measured = g
        // After a gap, start afresh instead of blending with an old reading.
        let isContinuous = (0...2).contains(dt)
        if !isContinuous { gravityError = Vec(0, 0, 0); lastingError = gravityError; headingError = nil; faultSeen = nil }
        if isContinuous, let a = m.a.flatMap(Vec.init) {
            gravityError = gravityError + (a - gravityError) * (1 - exp(-dt / Self.gravityCorrection))
            lastingError = lastingError + (a - lastingError) * (1 - exp(-dt / 10))
            if lastingError.length > Self.faultLimit { faultSeen = m.t }
        }
        g = g + gravityError
        let weight = isContinuous ? 1 - exp(-dt / Self.smoothing) : 1
        func blend(_ old: Vec?, _ new: Vec) -> Vec { old.map { $0 + (new - $0) * weight } ?? new }
        gravity = blend(gravity, g)
        // The attitude must agree with gravity; if not, show no heading rather than a wrong one.
        if let q = m.q, q.count == 4, measured.rotated(by: q).z < -0.9 {
            let now = axes.forward.rotated(by: q)
            bow = blend(bow, now)
            if let compass = Self.compass(field: m.b, down: g, forward: axes.forward) {
                let e = compass - atan2(-now.y, now.x), new = Vec(cos(e), sin(e), 0)
                let w = isContinuous ? 1 - exp(-dt / Self.headingCorrection) : 1
                headingError = headingError.map { $0 + (new - $0) * w } ?? new
            }
        } else {
            bow = nil
        }
    }

    /// Magnetic heading in radians from the field and gravity alone.
    private static func compass(field: [Double]?, down: Vec, forward: Vec) -> Double? {
        // The Earth's field is 25 to 65 µT; anything far outside that is a magnet or a bad reading.
        guard let b = field.flatMap(Vec.init), (20...80).contains(b.length), let down = down.unit,
              let east = down.cross(b).unit else { return nil }
        return atan2(forward.dot(east), forward.dot(east.cross(down)))
    }

    /// iOS's motion processing has lately contradicted the accelerometer. Heel is still right.
    public var isMotionFaulty: Bool {
        guard let motion, let faultSeen else { return false }
        return motion.t - faultSeen < 60
    }

    private mutating func apply(_ f: Fix) {
        fix = f
        fixCount += 1
        // After lost GPS the old speeds say nothing about the present.
        if let last = recent.last, f.t - last.t > Self.staleAfter { recent = [] }
        recent.append(f)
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
        guard !earlier.isEmpty else { return nil }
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
        // With no magnetic field to check against, show nothing in a fault rather than a wrong heading.
        if headingError == nil, isMotionFaulty { return nil }
        let correction = headingError.map { atan2($0.y, $0.x) } ?? 0
        return Angle.normalized((atan2(-bow.y, bow.x) + correction) * Angle.degrees + calibration.headingOffset)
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

    // MARK: Start line

    /// Where the phone is, or was a moment ago: between two fixes if there is a later one,
    /// otherwise carried forward at the last speed and course to make up for GPS delay.
    private func position(at time: Double) -> GeoPoint? {
        guard let last = recent.last else { return nil }
        if time < last.t, let i = recent.lastIndex(where: { $0.t <= time }) {
            let a = recent[i], b = recent[i + 1]
            let f = (time - a.t) / (b.t - a.t)
            return GeoPoint(lat: a.lat + (b.lat - a.lat) * f, lon: a.lon + (b.lon - a.lon) * f)
        }
        let p = GeoPoint(lat: last.lat, lon: last.lon)
        guard let sog = last.sog, let cog = last.cog else { return p }
        return p.moved(sog * min(max(time - last.t, 0), Self.staleAfter), towards: cog)
    }

    /// The bow's direction, from the compass, or from COG if there is none and the boat is moving.
    private func bowBearing(at now: Double) -> Double? {
        if let h = headingTrue(at: now) { return h }
        guard let fix = currentFix(at: now), let sog = fix.sog, sog >= 0.5 else { return nil }
        return fix.cog
    }

    private func hull(from phone: GeoPoint, bearing: Double) -> (bow: GeoPoint, stern: GeoPoint) {
        if calibration.onFoot == true { return (phone, phone) }
        let ahead = calibration.bowAhead ?? Calibration.defaultBowAhead
        let aside = calibration.phoneToStarboard ?? Calibration.defaultPhoneToStarboard
        let centre = phone.moved(-aside, towards: bearing + 90)
        return (centre.moved(ahead, towards: bearing), centre.moved(ahead - Calibration.hullLength, towards: bearing))
    }

    /// Where the bow is, for pinging an end of the line. When nearly stopped, the last five
    /// seconds are averaged. Nil without a usable position and direction.
    public func bowPosition(at now: Double) -> GeoPoint? {
        guard let fix = currentFix(at: now), fix.hAcc <= 20,
              let bearing = bowBearing(at: now), var phone = position(at: now) else { return nil }
        let last = recent.filter { fix.t - $0.t <= 5 }
        if last.count >= 3, last.allSatisfy({ ($0.sog ?? 0) < 0.5 }) {
            phone = GeoPoint(lat: last.map(\.lat).reduce(0, +) / Double(last.count),
                             lon: last.map(\.lon).reduce(0, +) / Double(last.count))
        }
        return hull(from: phone, bearing: bearing).bow
    }

    /// Metres that the furthest part of the hull is over the line at `time`.
    private func hullOver(_ line: StartLine, at time: Double, now: Double) -> Double? {
        guard currentFix(at: now) != nil, let bearing = bowBearing(at: now), let phone = position(at: time) else { return nil }
        let h = hull(from: phone, bearing: bearing)
        return max(line.courseSide(h.bow), line.courseSide(h.stern))
    }

    public func lineReading(at now: Double) -> LineReading? {
        guard let line = start.line, let over = hullOver(line, at: now, now: now),
              let bearing = bowBearing(at: now), let phone = position(at: now), let fix = currentFix(at: now) else { return nil }
        var reading = LineReading(distance: -over, beyond: line.beyond(hull(from: phone, bearing: bearing).bow))
        if over < 0, let sog = fix.sog, let cog = fix.cog {
            let closing = line.closing(speed: sog, bearing: cog)
            if closing > 0.3 { reading.timeToLine = -over / closing }
        }
        return reading
    }

    /// Seconds until the gun; negative after it.
    public func timeToGun(at now: Double) -> Double? { start.gun.map { $0 - now } }

    /// Seconds to lose before the gun; negative when late. Nil unless approaching the line.
    public func timeToBurn(at now: Double) -> Double? {
        guard let left = timeToGun(at: now), left > 0, let toLine = lineReading(at: now)?.timeToLine else { return nil }
        return left - toLine
    }

    private mutating func judgeStart(at now: Double) {
        guard let gun = start.gun, now >= gun, let line = start.line else { return }
        func verdict() -> StartResult? {
            hullOver(line, at: gun, now: now).map {
                $0 > lineUncertainty ? .ocs : $0 > -lineUncertainty ? .close : .clear
            }
        }
        if !gunJudged {
            gunJudged = true
            guard now - gun <= 3 else { return } // opened long after the start
            startResult = verdict()
            verdictIsProvisional = true
        }
        if verdictIsProvisional, let fix, fix.t >= gun {
            verdictIsProvisional = false
            if now - gun <= Self.staleAfter + 2 { startResult = verdict() ?? startResult }
        }
        if !verdictIsProvisional, startResult == .ocs || startResult == .close,
           let over = hullOver(line, at: now, now: now), over < -lineUncertainty {
            startResult = .returned
        }
    }

    /// Has to go 2 m back before it counts again, so that jitter on the line doesn't repeat it.
    private mutating func countCrossing(at now: Double) {
        guard start.gun == nil, let reading = lineReading(at: now) else { return }
        if reading.distance > 2 {
            isBehindLine = true
        } else if reading.distance < 0, isBehindLine {
            isBehindLine = false
            if reading.beyond == nil { untimedCrossings += 1 }
        }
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
