import Foundation

public enum ExportFormat: String, CaseIterable, Sendable {
    case gpx, csv, json
}

public enum Exporter {
    public static func data(_ session: Session, as format: ExportFormat) throws -> Data {
        switch format {
        case .gpx: return Data(gpx(session).utf8)
        case .csv: return Data(csv(session).utf8)
        case .json: return try json(session)
        }
    }

    /// Writes the export into `directory` and returns the file.
    public static func write(_ session: Session, as format: ExportFormat, to directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(filename(session.header) + "." + format.rawValue)
        try data(session, as: format).write(to: url, options: .atomic)
        return url
    }

    static func filename(_ h: SessionHeader) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: h.timeZone) ?? .gmt
        f.dateFormat = "yyyy-MM-dd-HHmm"
        let safe = h.name.map { $0.isLetter || $0.isNumber ? $0 : "-" }.prefix(60)
        return f.string(from: Date(timeIntervalSince1970: h.startedAt)) + "-" + String(safe)
    }

    /// Each fix with the instrument readings at the moment it arrived.
    private static func readings(_ session: Session) -> [(Fix, InstrumentState)] {
        var state = InstrumentState()
        return session.records.compactMap { record in
            state.apply(record)
            if case .fix(let f) = record { return (f, state) } else { return nil }
        }
    }

    // MARK: GPX

    /// A silence longer than this starts a new track segment, so maps don't draw across it.
    static let segmentGap = 10.0

    /// Speed (m/s), course and bearing (true heading) use Garmin's TrackPointExtension, which many tools read.
    /// Heel (degrees, positive to starboard) has no standard tag, so it has its own.
    static func gpx(_ session: Session) -> String {
        let time = isoFormatter()
        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Na Koja" xmlns="http://www.topografix.com/GPX/1/1" xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v2" xmlns:nk="https://github.com/pishi-ishi/Na-Koja">
        <metadata><name>\(xml(session.header.name))</name><time>\(iso(session.header.startedAt, time))</time></metadata>
        \(waypoints(session))<trk><name>\(xml(session.header.name))</name>

        """
        var last: Double?
        for (f, state) in readings(session) {
            if let l = last {
                if f.t - l > segmentGap { out += "</trkseg>\n<trkseg>\n" }
            } else {
                out += "<trkseg>\n"
            }
            last = f.t
            out += "<trkpt lat=\"\(num(f.lat, 7))\" lon=\"\(num(f.lon, 7))\">"
            if let alt = f.alt { out += "<ele>\(num(alt, 1))</ele>" }
            out += "<time>\(iso(f.t, time))</time>"
            let bearing = state.headingTrue(at: f.rx), heel = state.heel(at: f.rx)
            out += "<extensions>"
            if f.sog != nil || f.cog != nil || bearing != nil {
                out += "<gpxtpx:TrackPointExtension>"
                if let sog = f.sog { out += "<gpxtpx:speed>\(num(sog, 3))</gpxtpx:speed>" }
                if let cog = f.cog { out += "<gpxtpx:course>\(num(cog, 1))</gpxtpx:course>" }
                if let bearing { out += "<gpxtpx:bearing>\(num(bearing, 1))</gpxtpx:bearing>" }
                out += "</gpxtpx:TrackPointExtension>"
            }
            if let heel { out += "<nk:heel>\(num(heel, 1))</nk:heel>" }
            out += "</extensions>"
            out += "</trkpt>\n"
        }
        if last != nil { out += "</trkseg>\n" }
        return out + "</trk>\n</gpx>\n"
    }

    /// The start line as last set.
    private static func waypoints(_ session: Session) -> String {
        let setup = session.records.reversed().lazy.compactMap { r -> StartSetup? in
            if case .start(let s) = r, s.line != nil { return s } else { return nil }
        }.first
        return [("Pin end", setup?.pin), ("Committee boat end", setup?.boat)].compactMap { name, p in
            p.map { "<wpt lat=\"\(num($0.lat, 7))\" lon=\"\(num($0.lon, 7))\"><name>\(name)</name></wpt>\n" }
        }.joined()
    }

    // MARK: CSV

    /// One row per GPS fix, with heading and heel as displayed at that moment. `phone_heading_*`
    /// is the uncorrected compass, gravity the mean since the previous row.
    static func csv(_ session: Session) -> String {
        let time = isoFormatter()
        var out = "timestamp_utc,unix_time,received_unix_time,latitude,longitude,altitude_m,h_accuracy_m,"
            + "sog_knots,sog_accuracy_knots,cog_deg,cog_accuracy_deg,"
            + "heading_mag_deg,heading_true_deg,heel_deg,pitch_deg,"
            + "phone_heading_mag_deg,phone_heading_true_deg,phone_heading_accuracy_deg,"
            + "distance_to_line_m,time_to_gun_s,"
            + "gravity_x,gravity_y,gravity_z\n"
        var state = InstrumentState()
        var sum = [0.0, 0.0, 0.0], n = 0.0
        for record in session.records {
            state.apply(record)
            switch record {
            case .motion(let m) where m.g.count == 3:
                for i in 0..<3 { sum[i] += m.g[i] }
                n += 1
            case .fix(let f):
                let k = Units.knotsPerMps
                var row = [iso(f.t, time), num(f.t, 3), num(f.rx, 3), num(f.lat, 7), num(f.lon, 7),
                           num(f.alt, 1), num(f.hAcc, 1),
                           num(f.sog.map { $0 * k }, 2), num(f.sogAcc.map { $0 * k }, 2),
                           num(f.cog, 1), num(f.cogAcc, 1),
                           num(state.headingMagnetic(at: f.rx), 1), num(state.headingTrue(at: f.rx), 1),
                           num(state.heel(at: f.rx), 1), num(state.pitch(at: f.rx), 1),
                           num(state.heading?.mag, 1), num(state.heading?.tru, 1), num(state.heading?.acc, 1)]
                row += [num(state.lineReading(at: f.rx)?.distance, 1), num(state.timeToGun(at: f.rx), 1)]
                row += sum.map { n > 0 ? num($0 / n, 4) : "" }
                out += row.joined(separator: ",") + "\n"
                sum = [0, 0, 0]; n = 0
            default: break
            }
        }
        return out
    }

    // MARK: JSON

    /// `track` holds the calculated readings per fix; the rest is everything that was recorded,
    /// including full-rate motion.
    static func json(_ session: Session) throws -> Data {
        struct Point: Encodable {
            var t, lat, lon: Double
            var sogKnots, cog, headingMagnetic, headingTrue, heel, pitch: Double?
            var distanceToLine, timeToGun: Double?
        }
        struct Document: Encodable {
            var header: SessionHeader
            var track: [Point] = []
            var calibrations: [Calibration] = []
            var starts: [StartSetup] = []
            var fixes: [Fix] = []
            var headings: [Heading] = []
            var motion: [Motion] = []
            var events: [Event] = []
        }
        var doc = Document(header: session.header)
        for record in session.records {
            switch record {
            case .header: break
            case .fix(let v): doc.fixes.append(v)
            case .heading(let v): doc.headings.append(v)
            case .motion(let v): doc.motion.append(v)
            case .event(let v): doc.events.append(v)
            case .calibration(let v): doc.calibrations.append(v)
            case .start(let v): doc.starts.append(v)
            }
        }
        func r(_ v: Double?) -> Double? { v.map { ($0 * 100).rounded() / 100 } }
        doc.track = readings(session).map { f, s in
            Point(t: f.t, lat: f.lat, lon: f.lon, sogKnots: r(s.sogKnots(at: f.rx)), cog: r(f.cog),
                  headingMagnetic: r(s.headingMagnetic(at: f.rx)), headingTrue: r(s.headingTrue(at: f.rx)),
                  heel: r(s.heel(at: f.rx)), pitch: r(s.pitch(at: f.rx)),
                  distanceToLine: r(s.lineReading(at: f.rx)?.distance), timeToGun: r(s.timeToGun(at: f.rx)))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(doc)
    }

    // MARK: Formatting

    private static func isoFormatter() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }

    private static func iso(_ t: Double, _ f: ISO8601DateFormatter) -> String {
        f.string(from: Date(timeIntervalSince1970: t))
    }

    private static func num(_ v: Double?, _ places: Int) -> String {
        v.map { String(format: "%.\(places)f", $0) } ?? ""
    }

    private static func xml(_ s: String) -> String {
        // Control characters are illegal in XML 1.0 even when escaped.
        String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value >= 0x20 && $0.value < 0xFFFE || $0.value > 0xFFFF }))
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
