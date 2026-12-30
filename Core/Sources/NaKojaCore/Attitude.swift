import Foundation

/// How the phone sits in the boat. Recorded with each session, so replay and export
/// show what the crew saw.
public struct Calibration: Codable, Equatable, Sendable {
    /// When this calibration took effect in the recording.
    public var t: Double
    /// When the crew last set zero heel.
    public var levelledAt: Double?
    /// Gravity in the phone's axes with the boat upright. Nil until the crew sets it.
    public var level: [Double]?
    /// Added to the compass: covers a mount that isn't square to the boat, and nearby metal.
    public var headingOffset: Double
    /// Metres from the phone forward to the bow, and from the centreline to the phone
    /// (positive if the phone is to starboard). Nil in older recordings.
    public var bowAhead: Double?
    public var phoneToStarboard: Double?
    /// Testing on foot: distances are from the phone itself, with no boat around it.
    public var onFoot: Bool?

    /// Estimates for a phone at a J/24's companionway, until measured.
    public static let defaultBowAhead = 5.5
    public static let defaultPhoneToStarboard = 0.4
    /// J/24 length overall, metres.
    static let hullLength = 7.32

    public init(t: Double = 0, level: [Double]? = nil, levelledAt: Double? = nil, headingOffset: Double = 0,
                bowAhead: Double? = nil, phoneToStarboard: Double? = nil, onFoot: Bool? = nil) {
        self.t = t; self.levelledAt = levelledAt; self.level = level; self.headingOffset = headingOffset
        self.bowAhead = bowAhead; self.phoneToStarboard = phoneToStarboard; self.onFoot = onFoot
    }

    /// Averages gravity over several seconds of an upright boat. Nil if there is no data,
    /// or the phone lies too flat for "out of its back" to mean "towards the bow".
    public static func level(from samples: [[Double]]) -> [Double]? {
        let valid = samples.filter { $0.count == 3 }
        guard !valid.isEmpty, let mean = Vec(valid.reduce([0, 0, 0]) { [$0[0] + $1[0], $0[1] + $1[1], $0[2] + $1[2]] })?.unit,
              BoatAxes(down: mean) != nil else { return nil }
        return mean.array
    }
}

struct Vec: Equatable, Sendable {
    var x, y, z: Double
    init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
    init?(_ a: [Double]) { guard a.count == 3 else { return nil }; self.init(a[0], a[1], a[2]) }
    var array: [Double] { [x, y, z] }
    var length: Double { dot(self).squareRoot() }
    var unit: Vec? { length > 1e-6 ? self * (1 / length) : nil }
    func dot(_ o: Vec) -> Double { x * o.x + y * o.y + z * o.z }
    func cross(_ o: Vec) -> Vec { Vec(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x) }
    static func + (a: Vec, b: Vec) -> Vec { Vec(a.x + b.x, a.y + b.y, a.z + b.z) }
    static func - (a: Vec, b: Vec) -> Vec { a + b * -1 }
    static func * (a: Vec, s: Double) -> Vec { Vec(a.x * s, a.y * s, a.z * s) }

    /// Rotates by the unit quaternion w,x,y,z.
    func rotated(by q: [Double]) -> Vec {
        let u = Vec(q[1], q[2], q[3])
        let c = u.cross(self) * 2
        return self + c * q[0] + u.cross(c)
    }
}

/// The boat's directions in the phone's axes, for a phone whose screen faces aft.
struct BoatAxes: Equatable, Sendable {
    let down, forward, starboard: Vec

    init?(down: Vec) {
        // Forward is out of the phone's back, made level. Below about 25° off flat it is unreliable.
        let back = Vec(0, 0, -1)
        let level = back - down * back.dot(down)
        guard level.length > 0.42, let forward = level.unit else { return nil }
        self.down = down
        self.forward = forward
        starboard = down.cross(forward)
    }

    /// An exactly vertical phone, used until the crew sets level.
    static let upright = BoatAxes(down: Vec(0, -1, 0))!
}

enum Angle {
    static let degrees = 180 / Double.pi
    static func normalized(_ a: Double) -> Double {
        let r = a.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }
    /// Shortest turn from `a` to `b`, -180..<180.
    static func difference(_ a: Double, _ b: Double) -> Double { normalized(b - a + 180) - 180 }
}
