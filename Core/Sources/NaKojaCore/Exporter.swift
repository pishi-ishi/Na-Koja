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

    // MARK: GPX

    /// A silence longer than this starts a new track segment, so maps don't draw across it.
    static let segmentGap = 10.0

    /// Speed (m/s) and course use Garmin's TrackPointExtension, which many tools read.
    static func gpx(_ session: Session) -> String {
        let time = isoFormatter()
        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Na Koja" xmlns="http://www.topografix.com/GPX/1/1" xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v2">
        <metadata><name>\(xml(session.header.name))</name><time>\(iso(session.header.startedAt, time))</time></metadata>
        <trk><name>\(xml(session.header.name))</name>

        """
        var last: Double?
        for f in session.fixes {
            if let l = last {
                if f.t - l > segmentGap { out += "</trkseg>\n<trkseg>\n" }
            } else {
                out += "<trkseg>\n"
            }
            last = f.t
            out += "<trkpt lat=\"\(num(f.lat, 7))\" lon=\"\(num(f.lon, 7))\">"
            if let alt = f.alt { out += "<ele>\(num(alt, 1))</ele>" }
            out += "<time>\(iso(f.t, time))</time>"
            if f.sog != nil || f.cog != nil {
                out += "<extensions><gpxtpx:TrackPointExtension>"
                if let sog = f.sog { out += "<gpxtpx:speed>\(num(sog, 3))</gpxtpx:speed>" }
                if let cog = f.cog { out += "<gpxtpx:course>\(num(cog, 1))</gpxtpx:course>" }
                out += "</gpxtpx:TrackPointExtension></extensions>"
            }
            out += "</trkpt>\n"
        }
        if last != nil { out += "</trkseg>\n" }
        return out + "</trk>\n</gpx>\n"
    }

    // MARK: CSV

    /// One row per GPS fix. Compass is the latest reading, gravity the mean since the previous row.
    static func csv(_ session: Session) -> String {
        let time = isoFormatter()
        var out = "timestamp_utc,unix_time,received_unix_time,latitude,longitude,altitude_m,h_accuracy_m,"
            + "sog_knots,sog_accuracy_knots,cog_deg,cog_accuracy_deg,"
            + "phone_heading_mag_deg,phone_heading_true_deg,phone_heading_accuracy_deg,"
            + "gravity_x,gravity_y,gravity_z\n"
        var heading: Heading?
        var sum = [0.0, 0.0, 0.0], n = 0.0
        for record in session.records {
            switch record {
            case .heading(let h): heading = h
            case .motion(let m) where m.g.count == 3:
                for i in 0..<3 { sum[i] += m.g[i] }
                n += 1
            case .fix(let f):
                let k = Units.knotsPerMps
                var row = [iso(f.t, time), num(f.t, 3), num(f.rx, 3), num(f.lat, 7), num(f.lon, 7),
                           num(f.alt, 1), num(f.hAcc, 1),
                           num(f.sog.map { $0 * k }, 2), num(f.sogAcc.map { $0 * k }, 2),
                           num(f.cog, 1), num(f.cogAcc, 1),
                           num(heading?.mag, 1), num(heading?.tru, 1), num(heading?.acc, 1)]
                row += sum.map { n > 0 ? num($0 / n, 4) : "" }
                out += row.joined(separator: ",") + "\n"
                sum = [0, 0, 0]; n = 0
            default: break
            }
        }
        return out
    }

    // MARK: JSON

    /// Everything that was recorded, including full-rate motion.
    static func json(_ session: Session) throws -> Data {
        struct Document: Encodable {
            var header: SessionHeader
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
            }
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
