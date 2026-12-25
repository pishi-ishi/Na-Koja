import XCTest
@testable import NaKojaCore

final class CoreTests: XCTestCase {
    var dir: URL!
    let t0 = 1_800_000_000.0

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func header(_ name: String = "Race 1") -> SessionHeader {
        SessionHeader(name: name, startedAt: t0, timeZone: "UTC", device: "test", appVersion: "1")
    }
    func fix(_ dt: Double, lat: Double = 50, lon: Double = -1, hAcc: Double = 4, sog: Double? = 3, cog: Double? = 90) -> Fix {
        Fix(t: t0 + dt, rx: t0 + dt + 0.5, lat: lat, lon: lon, hAcc: hAcc, sog: sog, sogAcc: 0.2, cog: cog)
    }

    // MARK: Crash safety

    func testRoundTrip() throws {
        let demo = DemoSession.make(startedAt: t0, minutes: 1)
        let store = try SessionStore(directory: dir)
        try store.add(demo)
        XCTAssertEqual(try store.load(demo.header.id), demo)
    }

    func testDataSurvivesWithoutClose() throws {
        let url = dir.appendingPathComponent("a.nkj")
        let w = try SessionWriter(url: url, header: header())
        try w.append(.fix(fix(1)))
        try w.flush()
        try w.append(.fix(fix(2))) // never flushed: this is what a crash loses
        XCTAssertEqual(try Session(contentsOf: url).fixes.count, 1)
    }

    func testEveryPossibleTruncationIsReadable() throws {
        let url = dir.appendingPathComponent("a.nkj")
        let w = try SessionWriter(url: url, header: header())
        let headerSize = try Data(contentsOf: url).count
        for i in 1...3 { try w.append(.fix(fix(Double(i)))) }
        try w.close()
        let data = try Data(contentsOf: url)
        for cut in headerSize...data.count {
            let s = try Session(data: data.prefix(cut))
            XCTAssertLessThanOrEqual(s.skippedLines, 1)
            let wholeLines = data.prefix(cut).filter { $0 == 0x0A }.count - 1
            XCTAssertGreaterThanOrEqual(s.fixes.count, wholeLines)
        }
    }

    func testUnfinishedRecordingIsListedAndFlagged() throws {
        let store = try SessionStore(directory: dir)
        let h = header()
        let w = try SessionWriter(url: store.recordingURL(h.id), header: h)
        try w.append(.fix(fix(1)))
        try w.flush()
        XCTAssertTrue(try store.list(excluding: h.id).isEmpty)
        let s = try XCTUnwrap(store.list().first)
        XCTAssertFalse(s.endedCleanly)
        XCTAssertEqual(s.fixCount, 1)
    }

    func testBadNumberDoesNotDamageTheFile() throws {
        let url = dir.appendingPathComponent("a.nkj")
        let w = try SessionWriter(url: url, header: header())
        XCTAssertThrowsError(try w.append(.fix(fix(1, sog: .nan))))
        try w.append(.fix(fix(2)))
        try w.close()
        let s = try Session(contentsOf: url)
        XCTAssertEqual(s.skippedLines, 0)
        XCTAssertEqual(s.fixes.count, 1)
    }

    func testWriterRefusesToOverwrite() throws {
        let url = dir.appendingPathComponent("a.nkj")
        _ = try SessionWriter(url: url, header: header())
        XCTAssertThrowsError(try SessionWriter(url: url, header: header()))
    }

    func testRenameAndDelete() throws {
        let store = try SessionStore(directory: dir)
        let demo = DemoSession.make(startedAt: t0, minutes: 0.1)
        try store.add(demo)
        try store.rename(demo.header.id, to: "Wednesday")
        XCTAssertEqual(try store.load(demo.header.id).header.name, "Wednesday")
        try store.delete(demo.header.id)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    // MARK: Readings

    func testDistance() {
        // One minute of latitude is one nautical mile, to within the spherical model.
        XCTAssertEqual(Geo.distance(50, 0, 50 + 1 / 60, 0), 1852, accuracy: 3)
        XCTAssertEqual(Geo.distance(0, 179.9999, 0, -179.9999), 22.2, accuracy: 0.1)
    }

    func testDemoReadingsMatchHowItWasMade() throws {
        let demo = DemoSession.make(startedAt: t0, minutes: 5)
        let s = SessionSummary(session: demo)
        let travelled = demo.fixes.dropFirst().compactMap(\.sog).reduce(0, +)
        XCTAssertEqual(s.distance, travelled, accuracy: travelled * 0.02)
        XCTAssertEqual(s.duration, 300, accuracy: 0.001)
        XCTAssertTrue(s.endedCleanly)
    }

    func testMooredBoatLogsNoDistance() {
        var state = InstrumentState()
        for i in 0..<600 { state.apply(.fix(fix(Double(i), lat: 50 + (i % 2 == 0 ? 0 : 0.00002), sog: 0))) }
        XCTAssertEqual(state.distance, 0)
    }

    func testStaleReadingsAreHidden() {
        var state = InstrumentState()
        XCTAssertEqual(state.gpsStatus(at: t0), .none)
        state.apply(.fix(fix(0)))
        XCTAssertEqual(state.sogKnots(at: t0 + 1)!, 5.83, accuracy: 0.01)
        XCTAssertEqual(state.gpsStatus(at: t0 + 1), .good)
        XCTAssertNil(state.sogKnots(at: t0 + 5))
        XCTAssertNil(state.cog(at: t0 + 5))
        XCTAssertEqual(state.gpsStatus(at: t0 + 5), .stale)
    }

    func testSpeedTrend() throws {
        func trend(_ speeds: [Double?], gapBeforeLast: Double = 0) -> Double? {
            var s = InstrumentState(), t = 0.0
            for (i, knots) in speeds.enumerated() {
                t = Double(i) + (i == speeds.count - 1 ? gapBeforeLast : 0)
                s.apply(.fix(fix(t, sog: knots.map { $0 / Units.knotsPerMps })))
            }
            return s.sogTrendKnots(at: t0 + t + 0.6)
        }
        let steady = [Double?](repeating: 5.9, count: 20)
        XCTAssertEqual(try XCTUnwrap(trend(steady)), 0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(trend(steady + [6.1])), 0.2, accuracy: 1e-9, "a whole knot is nothing special")
        XCTAssertEqual(try XCTUnwrap(trend(steady + [5.4])), -0.5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(trend([Double?](repeating: 2, count: 10) + steady)), 0, accuracy: 1e-9, "old speeds are forgotten")
        XCTAssertNil(trend([5, 5, 5]), "too little history")
        XCTAssertNil(trend(steady + [6.1], gapBeforeLast: 8), "GPS was lost")
        XCTAssertNil(trend(steady + [nil]), "no speed now")
    }

    func testFixGate() {
        var gate = FixGate(startedAt: t0)
        XCTAssertFalse(gate.accepts(fix(-60)), "cached fix")
        XCTAssertFalse(gate.accepts(fix(1, hAcc: -1)), "invalid fix")
        XCTAssertTrue(gate.accepts(fix(1)))
        XCTAssertFalse(gate.accepts(fix(1)), "duplicate")
        XCTAssertTrue(gate.accepts(fix(2)))
        XCTAssertFalse(gate.accepts(fix(1.5)), "out of order")
    }

    func testReplayMatchesLive() {
        let demo = DemoSession.make(startedAt: t0, minutes: 3)
        var live = InstrumentState()
        for r in demo.records where r.arrival <= t0 + 100 { live.apply(r) }
        var replay = Replay(demo)
        replay.seek(to: 170)
        replay.seek(to: 100) // backwards restarts from zero
        XCTAssertEqual(replay.state, live)
        replay.seek(to: 9999)
        XCTAssertTrue(replay.isFinished)
        XCTAssertTrue(replay.state.isStopped)
    }

    // MARK: Heel and heading

    func state(_ g: [Double], q: [Double]? = nil, _ c: Calibration = Calibration(), variation: Double = 0) -> InstrumentState {
        var s = InstrumentState(calibration: c)
        s.apply(.heading(Heading(t: t0, mag: 10, tru: 10 + variation, acc: 5)))
        s.apply(.motion(Motion(t: t0, g: g, q: q)))
        return s
    }
    let d = Double.pi / 180

    func testHeelSign() {
        // Seen from the helm, right edge down means heeled to starboard. Phone x points right.
        XCTAssertEqual(state([sin(20 * d), -cos(20 * d), 0]).heel(at: t0)!, 20, accuracy: 1e-6)
        XCTAssertEqual(state([-sin(20 * d), -cos(20 * d), 0]).heel(at: t0)!, -20, accuracy: 1e-6)
        XCTAssertNil(state([0, -1, 0]).heel(at: t0 + 5), "stale")
    }

    func testHeelIsRightForACrookedLeaningMount() throws {
        // Mount leans back 25° and sits 7° crooked; the boat then heels 20° about its own axis.
        let down = Vec(sin(7 * d) * cos(25 * d), -cos(7 * d) * cos(25 * d), -sin(25 * d))
        let level = try XCTUnwrap(Calibration.level(from: [down.array, down.array]))
        let axes = try XCTUnwrap(BoatAxes(down: down))
        let heeled = axes.down * cos(20 * d) + axes.starboard * sin(20 * d)
        let c = Calibration(level: level)
        XCTAssertEqual(state(down.array, c).heel(at: t0)!, 0, accuracy: 1e-6)
        XCTAssertEqual(state(heeled.array, c).heel(at: t0)!, 20, accuracy: 1e-6)
        XCTAssertEqual(state(heeled.array, c).pitch(at: t0)!, 0, accuracy: 1e-6)
        // Bow up: gravity moves towards the stern.
        let bowUp = axes.down * cos(5 * d) - axes.forward * sin(5 * d)
        XCTAssertEqual(state(bowUp.array, c).pitch(at: t0)!, 5, accuracy: 1e-6)
    }

    func testFlatPhoneCannotBeCalibrated() {
        XCTAssertNil(Calibration.level(from: [[0, 0, -1]]))
        XCTAssertNil(Calibration.level(from: []))
    }

    func testHeadingFromKnownAttitudes() {
        // Worked out by hand: screen south, back north. Phone x = east, y = up, z = south.
        let north = [0.5, 0.5, -0.5, -0.5]
        XCTAssertEqual(Vec(1, 0, 0).rotated(by: north), Vec(0, -1, 0))
        XCTAssertEqual(Vec(0, 1, 0).rotated(by: north), Vec(0, 0, 1))
        XCTAssertEqual(abs(Angle.difference(0, state([0, -1, 0], q: north).headingMagnetic(at: t0)!)), 0, accuracy: 1e-6)
        // Phone x = north, y = up, so z (screen) = east and the back faces west.
        let h = 0.5.squareRoot()
        let west = [h, h, 0, 0]
        XCTAssertEqual(Vec(0, 1, 0).rotated(by: west).z, 1, accuracy: 1e-9)
        XCTAssertEqual(state([0, -1, 0], q: west).headingMagnetic(at: t0)!, 270, accuracy: 1e-6)
    }

    func testHeadingDoesNotChangeWithHeel() {
        for heading in stride(from: 0.0, to: 360, by: 15) {
            for heel in [-35.0, 0, 35] {
                let q = DemoSession.quaternion(heading: heading * d, heel: heel * d)
                let s = state([sin(heel * d), -cos(heel * d), 0], q: q)
                XCTAssertEqual(Angle.difference(heading, s.headingMagnetic(at: t0)!), 0, accuracy: 1e-6)
                XCTAssertEqual(s.heel(at: t0)!, heel, accuracy: 1e-6)
            }
        }
    }

    func testVariationAndOffset() {
        let q = DemoSession.quaternion(heading: 350 * d, heel: 0)
        let s = state([0, -1, 0], q: q, Calibration(headingOffset: 3), variation: 12.7)
        XCTAssertEqual(s.headingMagnetic(at: t0)!, 353, accuracy: 1e-6)
        XCTAssertEqual(s.headingTrue(at: t0)!, 5.7, accuracy: 1e-6)
    }

    func testMatchingCOG() throws {
        let q = DemoSession.quaternion(heading: 350 * d, heel: 0)
        var s = state([0, -1, 0], q: q, Calibration(headingOffset: 3), variation: 12)
        XCTAssertNil(s.headingOffsetMatchingCOG(at: t0), "needs speed")
        s.apply(.fix(fix(0, cog: 10)))
        let offset = try XCTUnwrap(s.headingOffsetMatchingCOG(at: t0 + 0.5))
        XCTAssertEqual(offset, 8, accuracy: 1e-6)
        s.apply(.calibration(Calibration(headingOffset: offset)))
        s.apply(.motion(Motion(t: t0 + 0.1, g: [0, -1, 0], q: q)))
        XCTAssertEqual(s.headingTrue(at: t0 + 0.5)!, 10, accuracy: 1e-6)
    }

    func testAttitudeThatContradictsGravityShowsNoHeading() {
        XCTAssertNil(state([0, 1, 0], q: [0.5, 0.5, -0.5, -0.5]).headingMagnetic(at: t0))
    }

    func testSmoothingAcrossNorth() {
        var s = InstrumentState()
        for i in 0..<100 {
            let q = DemoSession.quaternion(heading: (i % 2 == 0 ? 358 : 2) * d, heel: 0)
            s.apply(.motion(Motion(t: t0 + Double(i) / 10, g: [0, -1, 0], q: q)))
        }
        XCTAssertEqual(Angle.difference(0, s.headingMagnetic(at: t0 + 10)!), 0, accuracy: 0.5)
    }

    func testReplayAppliesMidRaceCalibrationWhenItHappened() {
        var demo = DemoSession.make(startedAt: t0, minutes: 1)
        let i = demo.records.firstIndex { $0.arrival >= t0 + 30 }!
        demo.records.insert(.calibration(Calibration(t: t0 + 30, level: [0, -1, 0], levelledAt: t0 - 99, headingOffset: 5)), at: i)
        var replay = Replay(demo)
        replay.seek(to: 20)
        XCTAssertEqual(replay.state.headingTrue(at: replay.now)!, 319, accuracy: 0.01)
        replay.seek(to: 40)
        XCTAssertEqual(replay.state.headingTrue(at: replay.now)!, 324, accuracy: 0.01)
    }

    func testV1RecordingStillGivesHeel() throws {
        var old = DemoSession.make(startedAt: t0, minutes: 1)
        old.records.removeAll { if case .calibration = $0 { return true } else { return false } }
        var replay = Replay(old)
        replay.seek(to: 40)
        XCTAssertEqual(try XCTUnwrap(replay.state.heel(at: replay.now)), -18, accuracy: 4)
        XCTAssertNil(replay.state.calibration.level)
    }

    // MARK: Export

    func testExportsAgreeOnHeelAndHeading() throws {
        let demo = DemoSession.make(startedAt: t0, minutes: 1)
        let rows = Exporter.csv(demo).split(separator: "\n").map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
        func cell(_ name: String) -> String { rows[50][rows[0].firstIndex(of: name)!] }
        XCTAssertEqual(cell("heading_true_deg"), "319.0")
        XCTAssertEqual(cell("heading_mag_deg"), "318.0")
        XCTAssertEqual(Double(cell("heel_deg"))!, -18, accuracy: 4)
        let points = Exporter.gpx(demo).components(separatedBy: "<trkpt")
        XCTAssertTrue(points[50].contains("<gpxtpx:bearing>319.0</gpxtpx:bearing>"))
        XCTAssertTrue(points[50].contains("<nk:heel>\(cell("heel_deg"))</nk:heel>"))
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: Exporter.json(demo)) as? [String: Any])
        let p = try XCTUnwrap((o["track"] as? [[String: Any]])?[49])
        XCTAssertEqual(p["heel"] as! Double, Double(cell("heel_deg"))!, accuracy: 0.051)
        XCTAssertEqual(p["headingTrue"] as! Double, 319, accuracy: 0.01)
    }


    func testGPX() throws {
        let s = Session(header: header("Fish & <Chips>\u{1}"), records: [
            .fix(fix(0)), .fix(fix(1, sog: nil, cog: nil)), .fix(fix(60)),
        ])
        let gpx = Exporter.gpx(s)
        XCTAssertTrue(gpx.contains("<name>Fish &amp; &lt;Chips&gt;</name>"))
        XCTAssertEqual(gpx.components(separatedBy: "<trkseg>").count - 1, 2, "a gap splits the track")
        XCTAssertEqual(gpx.components(separatedBy: "</trkseg>").count - 1, 2)
        XCTAssertTrue(gpx.contains("<time>2027-01-15T08:00:00.000Z</time><extensions>"))
        XCTAssertTrue(gpx.contains("<gpxtpx:speed>3.000</gpxtpx:speed><gpxtpx:course>90.0</gpxtpx:course>"))
    }

    func testCSV() {
        let s = Session(header: header(), records: [
            .motion(Motion(t: t0, g: [0.2, -1, 0])), .motion(Motion(t: t0, g: [0.4, -1, 0])),
            .heading(Heading(t: t0, mag: 100, acc: 5)),
            .fix(fix(1)), .fix(fix(2, sog: nil)),
        ])
        let rows = Exporter.csv(s).split(separator: "\n").map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.allSatisfy { $0.count == rows[0].count })
        func cell(_ row: Int, _ name: String) -> String { rows[row][rows[0].firstIndex(of: name)!] }
        XCTAssertEqual(cell(1, "sog_knots"), "5.83")
        XCTAssertEqual(cell(1, "gravity_x"), "0.3000")
        XCTAssertEqual(cell(1, "phone_heading_mag_deg"), "100.0")
        XCTAssertEqual(cell(2, "sog_knots"), "", "missing is blank, never zero")
        XCTAssertEqual(cell(2, "gravity_x"), "")
    }

    func testJSONHasEverything() throws {
        let demo = DemoSession.make(startedAt: t0, minutes: 1)
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: Exporter.json(demo)) as? [String: Any])
        XCTAssertEqual((o["fixes"] as? [Any])?.count, 60)
        XCTAssertEqual((o["motion"] as? [Any])?.count, 600)
        XCTAssertEqual((o["events"] as? [Any])?.count, 1)
    }

    func testEmptyRecordingExports() throws {
        for f in ExportFormat.allCases {
            XCTAssertFalse(try Exporter.data(Session(header: header(), records: []), as: f).isEmpty)
        }
    }

    func testFilenameIsSafe() {
        XCTAssertEqual(Exporter.filename(header("Race 1/../x")), "2027-01-15-0800-Race-1----x")
    }

    /// Set NAKOJA_SAMPLES to a folder to write demo exports for checking with other tools.
    func testWriteSamples() throws {
        guard let path = ProcessInfo.processInfo.environment["NAKOJA_SAMPLES"] else { throw XCTSkip("no folder") }
        for f in ExportFormat.allCases {
            _ = try Exporter.write(DemoSession.make(startedAt: t0), as: f, to: URL(fileURLWithPath: path))
        }
    }
}
