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

    // MARK: Export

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
