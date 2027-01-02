import Foundation

// All times are Unix seconds (UTC). All speeds are m/s and angles degrees,
// converted to knots only for display and export.

/// First line of every recording.
public struct SessionHeader: Codable, Equatable, Sendable {
    public static let currentFormat = 1

    public var format: Int
    public var id: UUID
    public var name: String
    public var startedAt: Double
    public var timeZone: String
    public var device: String
    public var appVersion: String

    public init(id: UUID = UUID(), name: String, startedAt: Double,
                timeZone: String = TimeZone.current.identifier,
                device: String, appVersion: String) {
        self.format = Self.currentFormat
        self.id = id
        self.name = name
        self.startedAt = startedAt
        self.timeZone = timeZone
        self.device = device
        self.appVersion = appVersion
    }
}

public struct Fix: Codable, Equatable, Sendable {
    /// When the position was true, according to the GPS.
    public var t: Double
    /// When the app received it. `rx - t` is the latency that start-line maths must correct.
    public var rx: Double
    public var lat: Double
    public var lon: Double
    public var hAcc: Double
    public var alt: Double?
    public var sog: Double?
    public var sogAcc: Double?
    public var cog: Double?
    public var cogAcc: Double?

    public init(t: Double, rx: Double, lat: Double, lon: Double, hAcc: Double,
                alt: Double? = nil, sog: Double? = nil, sogAcc: Double? = nil,
                cog: Double? = nil, cogAcc: Double? = nil) {
        self.t = t; self.rx = rx; self.lat = lat; self.lon = lon; self.hAcc = hAcc
        self.alt = alt; self.sog = sog; self.sogAcc = sogAcc; self.cog = cog; self.cogAcc = cogAcc
    }
}

/// Raw motion in the phone's own axes (x right, y top, z out of the screen).
/// Kept raw so heel and heading can be computed later for any mounting position.
public struct Motion: Codable, Equatable, Sendable {
    public var t: Double
    /// Gravity direction, in g.
    public var g: [Double]
    /// Acceleration without gravity, in g.
    public var a: [Double]?
    /// Rotation rate, rad/s.
    public var r: [Double]?
    /// Attitude quaternion w,x,y,z relative to magnetic north, z up.
    public var q: [Double]?
    /// Magnetic field with the phone's own magnetism removed, microtesla. Nil until iOS has calibrated it.
    public var b: [Double]?
    /// Sensor readings untouched by iOS, to find out what went wrong: gyro in rad/s, magnetometer in microtesla.
    public var rawGyro: [Double]?
    public var rawField: [Double]?

    public init(t: Double, g: [Double], a: [Double]? = nil, r: [Double]? = nil, q: [Double]? = nil,
                b: [Double]? = nil, rawGyro: [Double]? = nil, rawField: [Double]? = nil) {
        self.t = t; self.g = g; self.a = a; self.r = r; self.q = q
        self.b = b; self.rawGyro = rawGyro; self.rawField = rawField
    }
}

/// Phone compass reading. This is where the phone points, not yet the boat.
public struct Heading: Codable, Equatable, Sendable {
    public var t: Double
    public var mag: Double
    public var tru: Double?
    public var acc: Double

    public init(t: Double, mag: Double, tru: Double? = nil, acc: Double) {
        self.t = t; self.mag = mag; self.tru = tru; self.acc = acc
    }
}

public struct Event: Codable, Equatable, Sendable {
    public var t: Double
    public var type: String
    public var note: String?

    public static let stop = "stop"
    /// How hot the phone is, in the note.
    public static let thermal = "thermal"

    public init(t: Double, type: String, note: String? = nil) {
        self.t = t; self.type = type; self.note = note
    }
}

/// One line of a recording: a JSON object tagged with its kind in `k`.
public enum LogRecord: Codable, Equatable, Sendable {
    case header(SessionHeader)
    case fix(Fix)
    case motion(Motion)
    case heading(Heading)
    case event(Event)
    case calibration(Calibration)
    case start(StartSetup)

    private enum Key: String, CodingKey { case k }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        switch try c.decode(String.self, forKey: .k) {
        case "header": self = .header(try SessionHeader(from: decoder))
        case "fix": self = .fix(try Fix(from: decoder))
        case "motion": self = .motion(try Motion(from: decoder))
        case "heading": self = .heading(try Heading(from: decoder))
        case "event": self = .event(try Event(from: decoder))
        case "calibration": self = .calibration(try Calibration(from: decoder))
        case "start": self = .start(try StartSetup(from: decoder))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .k, in: c, debugDescription: "Unknown kind \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .header(let v): try c.encode("header", forKey: .k); try v.encode(to: encoder)
        case .fix(let v): try c.encode("fix", forKey: .k); try v.encode(to: encoder)
        case .motion(let v): try c.encode("motion", forKey: .k); try v.encode(to: encoder)
        case .heading(let v): try c.encode("heading", forKey: .k); try v.encode(to: encoder)
        case .event(let v): try c.encode("event", forKey: .k); try v.encode(to: encoder)
        case .calibration(let v): try c.encode("calibration", forKey: .k); try v.encode(to: encoder)
        case .start(let v): try c.encode("start", forKey: .k); try v.encode(to: encoder)
        }
    }

    /// When the app learned of this record. Replay uses it to reproduce live timing.
    public var arrival: Double {
        switch self {
        case .header(let v): return v.startedAt
        case .fix(let v): return v.rx
        case .motion(let v): return v.t
        case .heading(let v): return v.t
        case .event(let v): return v.t
        case .calibration(let v): return v.t
        case .start(let v): return v.t
        }
    }
}
