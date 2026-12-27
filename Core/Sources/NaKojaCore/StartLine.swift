import Foundation

public struct GeoPoint: Codable, Equatable, Sendable {
    public var lat, lon: Double
    public init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon }

    /// Metres east and north of `origin`. Flat-earth, which is exact enough within a race course.
    func offset(from origin: GeoPoint) -> (x: Double, y: Double) {
        let metres = Geo.earthRadius * .pi / 180
        return ((lon - origin.lon) * metres * cos(origin.lat * .pi / 180), (lat - origin.lat) * metres)
    }

    /// The point `distance` metres away towards `bearing` (true degrees).
    public func moved(_ distance: Double, towards bearing: Double) -> GeoPoint {
        let metres = Geo.earthRadius * .pi / 180, b = bearing * .pi / 180
        return GeoPoint(lat: lat + distance * cos(b) / metres,
                        lon: lon + distance * sin(b) / (metres * cos(lat * .pi / 180)))
    }
}

public enum LineEnd: String, Codable, Sendable { case pin, boat }

/// Everything the crew has set for the start. Written whole each time any of it changes.
public struct StartSetup: Codable, Equatable, Sendable {
    public var t: Double
    public var pin: GeoPoint?
    public var boat: GeoPoint?
    /// When the starting signal is due, or was made.
    public var gun: Double?

    public init(t: Double = 0, pin: GeoPoint? = nil, boat: GeoPoint? = nil, gun: Double? = nil) {
        self.t = t; self.pin = pin; self.boat = boat; self.gun = gun
    }

    public subscript(end: LineEnd) -> GeoPoint? {
        get { end == .pin ? pin : boat }
        set { if end == .pin { pin = newValue } else { boat = newValue } }
    }

    public var line: StartLine? { StartLine(pin: pin, boat: boat) }

    /// Moves the gun so that the countdown reads a whole minute, whichever is nearer.
    public mutating func syncToMinute(at now: Double) {
        guard let gun, gun > now else { return }
        self.gun = now + ((gun - now) / 60).rounded() * 60
    }
}

/// The usual layout: looking up the course, the pin is on the left and the committee boat on the right.
public struct StartLine: Equatable, Sendable {
    public let pin, boat: GeoPoint
    public let length: Double
    private let unit: (x: Double, y: Double)

    init?(pin: GeoPoint?, boat: GeoPoint?) {
        guard let pin, let boat else { return nil }
        let d = boat.offset(from: pin)
        length = hypot(d.x, d.y)
        guard length >= 5 else { return nil } // both ends pinged in one place
        self.pin = pin
        self.boat = boat
        unit = (d.x / length, d.y / length)
    }

    public static func == (a: StartLine, b: StartLine) -> Bool { a.pin == b.pin && a.boat == b.boat }

    /// Metres on the course side of the line or its extensions; negative on the pre-start side.
    func courseSide(_ p: GeoPoint) -> Double {
        let d = p.offset(from: pin)
        return d.y * unit.x - d.x * unit.y
    }

    /// The end that `p` lies beyond, if any.
    func beyond(_ p: GeoPoint) -> LineEnd? {
        let d = p.offset(from: pin)
        let along = d.x * unit.x + d.y * unit.y
        return along < 0 ? .pin : along > length ? .boat : nil
    }

    /// Speed towards the course side for a boat moving at `speed` towards `bearing`.
    func closing(speed: Double, bearing: Double) -> Double {
        let b = bearing * .pi / 180
        return speed * (cos(b) * unit.x - sin(b) * unit.y)
    }
}

/// Where the hull is relative to the line.
public struct LineReading: Equatable, Sendable {
    /// Metres still to go for the nearest part of the hull; negative when over.
    public var distance: Double
    /// Set when the bow is past one end, where crossing would not count.
    public var beyond: LineEnd?
    /// Seconds to reach the line at the present speed and course. Nil if not approaching.
    public var timeToLine: Double?
}

public enum StartResult: String, Codable, Sendable {
    /// Behind the line at the gun by more than the GPS can be wrong.
    case clear
    /// Within GPS error of the line at the gun. Watch the race committee.
    case close
    /// Over the line at the gun.
    case ocs
    /// Was over or close, and has since been wholly back behind the line.
    case returned
}

/// Sounds during the countdown.
public enum StartCue: Equatable, Sendable {
    case minute, tick, gun

    /// The cue due when the time left moves from `before` to `after` seconds.
    public static func between(_ before: Double, _ after: Double) -> StartCue? {
        // A long jump means the app was away or the clock was reset: don't sound late.
        guard after < before, before - after < 1 else { return nil }
        let second = ceil(before) - 1
        guard after <= second, second >= 0, second <= 600 else { return nil }
        if second == 0 { return .gun }
        if second.truncatingRemainder(dividingBy: 60) == 0 { return .minute }
        return second <= 10 || second == 20 || second == 30 ? .tick : nil
    }
}
