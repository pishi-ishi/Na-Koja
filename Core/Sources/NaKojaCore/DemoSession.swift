import Foundation

/// A made-up upwind beat, for trying the app and its replay without going sailing.
public enum DemoSession {
    public static func make(startedAt: Double, minutes: Double = 10) -> Session {
        let header = SessionHeader(name: "Demo beat", startedAt: startedAt, device: "Simulated", appVersion: "demo")
        var records: [LogRecord] = []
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
            for i in 0..<10 {
                records.append(.motion(Motion(t: t + Double(i) / 10, g: [sin(heel), -cos(heel), 0])))
            }
            records.append(.heading(Heading(t: t + 0.9, mag: cog, tru: cog, acc: 5)))
            lat += sog * cos(cog * .pi / 180) / 111_195
            lon += sog * sin(cog * .pi / 180) / (111_195 * cos(lat * .pi / 180))
            records.append(.fix(Fix(t: t + 0.3, rx: t + 0.95, lat: lat, lon: lon, hAcc: 4, alt: 1,
                                    sog: sog, sogAcc: 0.2, cog: cog, cogAcc: 4)))
        }
        records.append(.event(Event(t: startedAt + minutes * 60, type: Event.stop)))
        return Session(header: header, records: records)
    }
}
