import Foundation

/// A made-up upwind beat, for trying the app and its replay without going sailing.
public enum DemoSession {
    static let variation = 1.0

    /// Attitude of a vertical phone facing aft, reference axes north, west, up.
    static func quaternion(heading h: Double, heel: Double) -> [Double] {
        // Facing north, then turned by -h about up, then heeled about the phone's own z axis.
        func times(_ a: [Double], _ b: [Double]) -> [Double] {
            [a[0] * b[0] - a[1] * b[1] - a[2] * b[2] - a[3] * b[3],
             a[0] * b[1] + a[1] * b[0] + a[2] * b[3] - a[3] * b[2],
             a[0] * b[2] - a[1] * b[3] + a[2] * b[0] + a[3] * b[1],
             a[0] * b[3] + a[1] * b[2] - a[2] * b[1] + a[3] * b[0]]
        }
        let turned = times([cos(h / 2), 0, 0, -sin(h / 2)], [0.5, 0.5, -0.5, -0.5])
        return times(turned, [cos(heel / 2), 0, 0, -sin(heel / 2)])
    }

    public static func make(startedAt: Double, minutes: Double = 10) -> Session {
        let header = SessionHeader(name: "Demo beat", startedAt: startedAt, device: "Simulated", appVersion: "demo")
        var records: [LogRecord] = [.calibration(Calibration(t: startedAt, level: [0, -1, 0]))]
        var lat = 50.74, lon = -1.38
        for second in 0..<Int(minutes * 60) {
            let t = startedAt + Double(second)
            // Wind from the north: starboard tack steers 315, port tack 45.
            let starboardTack = (second / 90) % 2 == 0
            let cog = starboardTack ? 315.0 : 45.0
            let sinceTack = Double(second % 90)
            let sog = (5.6 - 2.6 * exp(-sinceTack / 8) + 0.2 * sin(t / 7)) / Units.knotsPerMps
            // Starboard tack: wind from the right, so the boat heels left (negative).
            let steadyHeel = 18.0 + 3 * sin(t / 5)
            let heel = (starboardTack ? -1.0 : 1.0) * steadyHeel * (1 - exp(-sinceTack / 4)) * .pi / 180
            // Leeway: the bow points 4° closer to the wind than the boat moves.
            let magnetic = (starboardTack ? cog + 4 : cog - 4) - variation
            let q = quaternion(heading: magnetic * .pi / 180, heel: heel)
            for i in 0..<10 {
                records.append(.motion(Motion(t: t + Double(i) / 10, g: [sin(heel), -cos(heel), 0], q: q)))
            }
            records.append(.heading(Heading(t: t + 0.9, mag: magnetic, tru: magnetic + variation, acc: 5)))
            lat += sog * cos(cog * .pi / 180) / 111_195
            lon += sog * sin(cog * .pi / 180) / (111_195 * cos(lat * .pi / 180))
            records.append(.fix(Fix(t: t + 0.3, rx: t + 0.95, lat: lat, lon: lon, hAcc: 4, alt: 1,
                                    sog: sog, sogAcc: 0.2, cog: cog, cogAcc: 4)))
        }
        records.append(.event(Event(t: startedAt + minutes * 60, type: Event.stop)))
        return Session(header: header, records: records)
    }

    /// A made-up start: over early by about five metres, back behind the line, then away.
    public static func start(startedAt: Double) -> Session {
        let header = SessionHeader(name: "Demo start", startedAt: startedAt, device: "Simulated", appVersion: "demo")
        let gun = startedAt + 60, step = 0.1
        // Until second, true course, knots. Wind from the north, line east-west.
        let legs = [(30.0, 90.0, 4.0), (62, 0, 5), (64, 90, 4), (80, 180, 4), (83, 90, 3), (120, 0, 5)]
        var phone = GeoPoint(lat: 50.74, lon: -1.38), path: [(t: Double, p: GeoPoint, cog: Double, sog: Double)] = []
        for i in 0..<1200 {
            let s = Double(i) * step
            let leg = legs.first { s < $0.0 }!
            path.append((startedAt + s, phone, leg.1, leg.2 / Units.knotsPerMps))
            phone = phone.moved(leg.2 / Units.knotsPerMps * step, towards: leg.1)
        }
        // Lay the line five metres behind where the bow is at the gun.
        let atGun = path[600].p.moved(Calibration.defaultBowAhead - 5, towards: 0)
        let setup = StartSetup(t: startedAt, pin: atGun.moved(60, towards: 270), boat: atGun.moved(40, towards: 90), gun: gun)
        var records: [LogRecord] = [
            .calibration(Calibration(t: startedAt, level: [0, -1, 0])),
            .start(setup),
            .heading(Heading(t: startedAt, mag: 0, tru: variation, acc: 5)),
        ]
        for (i, s) in path.enumerated() {
            let heel = s.cog == 180 ? 0.0 : 12 * Double.pi / 180
            records.append(.motion(Motion(t: s.t, g: [sin(heel), -cos(heel), 0],
                                          q: quaternion(heading: (s.cog - variation) * .pi / 180, heel: heel))))
            // Fixes arrive 0.6 s after they were true.
            if i % 10 == 6 {
                let f = path[i - 6]
                records.append(.fix(Fix(t: f.t, rx: s.t, lat: f.p.lat, lon: f.p.lon, hAcc: 4, sog: f.sog, sogAcc: 0.2, cog: f.cog, cogAcc: 4)))
            }
        }
        records.append(.event(Event(t: startedAt + 120, type: Event.stop)))
        return Session(header: header, records: records)
    }
}
