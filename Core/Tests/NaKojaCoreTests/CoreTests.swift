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

    /// iOS's idea of gravity and heading wanders off while the boat holds 300° magnetic and 15° of heel.
    /// Each step gives the error in iOS's heading to add, and whether the magnetic field is known.
    func drifting(field: Bool) -> InstrumentState {
        var s = InstrumentState()
        s.apply(.heading(Heading(t: t0, mag: 0, tru: 0, acc: 5)))
        let heading = 300 * d, heel = 15 * d, dip = -64 * d // the field in Sydney points up
        let axes = BoatAxes.upright
        let down = axes.down * cos(heel) + axes.starboard * sin(heel)
        let right = axes.starboard * cos(heel) - axes.down * sin(heel)
        let north = axes.forward * cos(heading) - right * sin(heading)
        let b = (north * cos(dip) + down * sin(dip)) * 57
        for i in 0...6000 {
            let t = Double(i) / 10, wrong = min(1, t / 600)
            let g = axes.down * cos(heel - 40 * d * wrong) + axes.starboard * sin(heel - 40 * d * wrong)
            s.apply(.motion(Motion(t: t0 + t, g: g.array, a: (down - g).array,
                                   q: DemoSession.quaternion(heading: heading + 150 * d * wrong, heel: heel - 40 * d * wrong),
                                   b: field ? b.array : nil)))
        }
        return s
    }

    func testSensorFaultIsCorrected() {
        let s = drifting(field: true)
        XCTAssertTrue(s.isMotionFaulty)
        XCTAssertEqual(s.heel(at: t0 + 600)!, 15, accuracy: 1)
        XCTAssertEqual(Angle.difference(300, s.headingMagnetic(at: t0 + 600)!), 0, accuracy: 3)
    }

    func testFaultWithoutAFieldShowsNoHeading() {
        let s = drifting(field: false)
        XCTAssertEqual(s.heel(at: t0 + 600)!, 15, accuracy: 1)
        XCTAssertNil(s.headingMagnetic(at: t0 + 600))
    }

    func testCompassAgreesWithAttitude() {
        for heading in stride(from: 0.0, to: 360, by: 30) {
            for heel in [-30.0, 0, 30] {
                let q = DemoSession.quaternion(heading: heading * d, heel: heel * d)
                // North and up seen from the phone: undo the attitude.
                let back = [q[0], -q[1], -q[2], -q[3]]
                let b = Vec(25, 0, 51).rotated(by: back)
                var s = state([sin(heel * d), -cos(heel * d), 0], q: q)
                s.apply(.motion(Motion(t: t0 + 0.1, g: [sin(heel * d), -cos(heel * d), 0], a: [0, 0, 0], q: q, b: b.array)))
                XCTAssertEqual(Angle.difference(heading, s.headingMagnetic(at: t0 + 0.1)!), 0, accuracy: 1e-4)
            }
        }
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

    // MARK: Start line

    let pin = GeoPoint(lat: 50, lon: -1)
    /// Line runs 100 m east from the pin, so the course is to the north.
    func setup(gun: Double? = nil) -> StartSetup { StartSetup(t: t0, pin: pin, boat: pin.moved(100, towards: 90), gun: gun) }

    /// A phone at `north`, `east` metres from the pin, bow towards `heading`, moving at `sog` m/s over `cog`.
    func onWater(north: Double, east: Double = 50, heading: Double = 0, sog: Double = 0, cog: Double = 0,
                 _ s: StartSetup, at t: Double = 0, latency: Double = 0) -> InstrumentState {
        var state = InstrumentState(calibration: Calibration(bowAhead: 5, phoneToStarboard: 0), start: s)
        let p = pin.moved(north, towards: 0).moved(east, towards: 90)
        state.apply(.heading(Heading(t: t0 + t, mag: 0, tru: 0, acc: 5)))
        state.apply(.motion(Motion(t: t0 + t, g: [0, -1, 0], q: DemoSession.quaternion(heading: heading * d, heel: 0))))
        state.apply(.fix(Fix(t: t0 + t - latency, rx: t0 + t, lat: p.lat, lon: p.lon, hAcc: 4, sog: sog, sogAcc: 0.1, cog: cog)))
        return state
    }

    func testDistanceIsFromTheBow() {
        XCTAssertEqual(onWater(north: -20, setup()).lineReading(at: t0)!.distance, 15, accuracy: 0.01)
        XCTAssertEqual(onWater(north: -3, setup()).lineReading(at: t0)!.distance, -2, accuracy: 0.01, "phone behind, bow over")
        // Pointing away, the stern (2.32 m behind the phone) is nearest.
        XCTAssertEqual(onWater(north: -20, heading: 180, setup()).lineReading(at: t0)!.distance, 17.68, accuracy: 0.01)
        // Parallel to the line.
        XCTAssertEqual(onWater(north: -20, heading: 90, setup()).lineReading(at: t0)!.distance, 20, accuracy: 0.01)
    }

    func testPhoneOffTheCentreline() {
        var s = onWater(north: -20, heading: 90, setup())
        s.apply(.calibration(Calibration(t: t0, bowAhead: 5, phoneToStarboard: 0.4)))
        s.apply(.motion(Motion(t: t0 + 0.1, g: [0, -1, 0], q: DemoSession.quaternion(heading: 90 * d, heel: 0))))
        // Heading east, starboard is south, so the centreline is nearer the line than the phone.
        XCTAssertEqual(s.lineReading(at: t0 + 0.1)!.distance, 19.6, accuracy: 0.01)
    }

    func testCourseSideFollowsTheEndsForAnyWind() {
        for wind in stride(from: 0.0, to: 360, by: 30) {
            let line = StartLine(pin: pin, boat: pin.moved(100, towards: wind + 90))!
            let middle = pin.moved(50, towards: wind + 90)
            XCTAssertEqual(line.courseSide(middle.moved(10, towards: wind)), 10, accuracy: 0.01)
            XCTAssertEqual(line.courseSide(middle.moved(10, towards: wind + 180)), -10, accuracy: 0.01)
            XCTAssertEqual(line.closing(speed: 3, bearing: wind + 60), 1.5, accuracy: 1e-6)
        }
        XCTAssertNil(StartLine(pin: pin, boat: pin.moved(2, towards: 90)), "both ends in one place")
        XCTAssertNil(StartLine(pin: pin, boat: nil))
    }

    func testBeyondTheEnds() {
        XCTAssertNil(onWater(north: -20, setup()).lineReading(at: t0)!.beyond)
        XCTAssertEqual(onWater(north: -20, east: -5, setup()).lineReading(at: t0)!.beyond, .pin)
        XCTAssertEqual(onWater(north: -20, east: 105, setup()).lineReading(at: t0)!.beyond, .boat)
    }

    func testTimeToLineAndBurn() {
        let s = onWater(north: -35, sog: 3, setup(gun: t0 + 25))
        XCTAssertEqual(s.lineReading(at: t0)!.timeToLine!, 10, accuracy: 0.01)
        XCTAssertEqual(s.timeToBurn(at: t0)!, 15, accuracy: 0.01)
        XCTAssertNil(onWater(north: -35, heading: 90, sog: 3, cog: 90, setup()).lineReading(at: t0)!.timeToLine, "sailing along it")
        XCTAssertNil(onWater(north: 5, sog: 3, setup()).lineReading(at: t0)!.timeToLine, "already over")
    }

    func testGPSDelayIsMadeUp() {
        // The fix was true 0.8 s ago; at 3 m/s the boat is 2.4 m further on.
        XCTAssertEqual(onWater(north: -20, sog: 3, setup(), latency: 0.8).lineReading(at: t0)!.distance, 12.6, accuracy: 0.01)
    }

    func testPing() throws {
        let p = try XCTUnwrap(onWater(north: -20, StartSetup()).bowPosition(at: t0))
        XCTAssertEqual(p.offset(from: pin).y, -15, accuracy: 0.01)
        XCTAssertNil(InstrumentState().bowPosition(at: t0))
        XCTAssertNil(onWater(north: -20, StartSetup()).bowPosition(at: t0 + 10), "stale")
        // Stopped: averages out jitter.
        var s = onWater(north: -20, StartSetup())
        for i in 1...4 {
            let j = pin.moved(i % 2 == 0 ? -18 : -22, towards: 0).moved(50, towards: 90)
            s.apply(.motion(Motion(t: t0 + Double(i), g: [0, -1, 0], q: DemoSession.quaternion(heading: 0, heel: 0))))
            s.apply(.fix(Fix(t: t0 + Double(i), rx: t0 + Double(i), lat: j.lat, lon: j.lon, hAcc: 4, sog: 0.1)))
        }
        XCTAssertEqual(try XCTUnwrap(s.bowPosition(at: t0 + 4)).offset(from: pin).y, -15, accuracy: 0.01)
    }

    func result(bowOverAtGun over: Double) -> StartResult? {
        // Sailing north at 3 m/s; phone is 5 m behind the bow. Gun half way between fixes, fixes 0.6 s late.
        let gun = t0 + 10.5
        var s = InstrumentState(calibration: Calibration(bowAhead: 5, phoneToStarboard: 0), start: setup(gun: gun))
        s.apply(.heading(Heading(t: t0, mag: 0, tru: 0, acc: 5)))
        for i in 0..<130 {
            let t = t0 + Double(i) / 10
            s.apply(.motion(Motion(t: t, g: [0, -1, 0], q: DemoSession.quaternion(heading: 0, heel: 0))))
            if t < gun { XCTAssertNil(s.startResult) }
            if i % 10 == 6 {
                let p = pin.moved(over - 5 + 3 * (t - 0.6 - gun), towards: 0).moved(50, towards: 90)
                s.apply(.fix(Fix(t: t - 0.6, rx: t, lat: p.lat, lon: p.lon, hAcc: 4, sog: 3, cog: 0)))
            }
        }
        return s.startResult
    }

    func testOCS() {
        XCTAssertEqual(result(bowOverAtGun: 3), .ocs)
        XCTAssertEqual(result(bowOverAtGun: 1), .close)
        XCTAssertEqual(result(bowOverAtGun: -1), .close, "legal, but the GPS can't be sure")
        XCTAssertEqual(result(bowOverAtGun: -3), .clear, "crossing after the gun is a good start")
    }

    func testDemoStartIsOCSAndReturns() {
        var replay = Replay(DemoSession.start(startedAt: t0))
        replay.seek(to: 59.9)
        XCTAssertNil(replay.state.startResult)
        replay.seek(to: 62)
        XCTAssertEqual(replay.state.startResult, .ocs)
        replay.seek(to: 66)
        XCTAssertEqual(replay.state.startResult, .ocs, "still over")
        XCTAssertLessThan(replay.state.lineReading(at: replay.now)!.distance, 0)
        replay.seek(to: 80)
        XCTAssertEqual(replay.state.startResult, .returned)
        replay.seek(to: 119)
        XCTAssertEqual(replay.state.startResult, .returned, "crossing again is the real start")
    }

    func testNoVerdictWithoutLineOrGPSAndAfterRestart() {
        XCTAssertNil(onWater(north: 20, StartSetup(gun: t0 - 1)).startResult, "no line")
        XCTAssertNil(onWater(north: 20, setup(gun: t0 - 60)).startResult, "app opened long after the gun")
        var s = onWater(north: 20, setup(gun: t0 + 30))
        s.apply(.motion(Motion(t: t0 + 30.1, g: [0, -1, 0])))
        XCTAssertNil(s.startResult, "GPS lost")
    }

    func testRecallStartsAfresh() {
        var s = onWater(north: 20, setup(gun: t0 - 1))
        XCTAssertEqual(s.startResult, .ocs)
        s.apply(.start(setup(gun: t0 + 300)))
        XCTAssertNil(s.startResult)
    }

    /// Walks north over the line and back; the last leg is within the 2 m of jitter allowance.
    func crossings(gun: Double? = nil, east: Double = 50) -> Int {
        var s = InstrumentState(calibration: Calibration(onFoot: true), start: setup(gun: gun))
        s.apply(.heading(Heading(t: t0, mag: 0, tru: 0, acc: 5)))
        for (i, north) in [-6.0, -3, -1, 1, 3, 1, -1, 1, -1, -3, 1].enumerated() {
            let t = t0 + Double(i), p = pin.moved(north, towards: 0).moved(east, towards: 90)
            s.apply(.motion(Motion(t: t, g: [0, -1, 0], q: DemoSession.quaternion(heading: 0, heel: 0))))
            s.apply(.fix(Fix(t: t, rx: t, lat: p.lat, lon: p.lon, hAcc: 4, sog: 0)))
        }
        return s.untimedCrossings
    }

    func testCrossingWithoutTheTimer() {
        XCTAssertEqual(crossings(), 2, "not repeated by jitter")
        XCTAssertEqual(crossings(gun: t0 + 300), 0, "the countdown has its own alarms")
        XCTAssertEqual(crossings(east: 105), 0, "round the end")
    }

    func testOnFootIgnoresTheBoat() {
        var s = onWater(north: -20, setup())
        s.apply(.calibration(Calibration(t: t0, bowAhead: 5, phoneToStarboard: 0.4, onFoot: true)))
        for heading in [0.0, 90, 180, 270] {
            for i in 1...50 { s.apply(.motion(Motion(t: t0 + Double(i) / 100, g: [0, -1, 0], q: DemoSession.quaternion(heading: heading * d, heel: 0)))) }
            XCTAssertEqual(s.lineReading(at: t0 + 0.5)!.distance, 20, accuracy: 0.01)
        }
    }

    func testWeakGPSWidensTheMargin() {
        // Bow 4 m over at the gun: a definite OCS with good GPS, too close to call with weak.
        for (accuracy, expected) in [(4.0, StartResult.ocs), (14, .close)] {
            var s = onWater(north: -1, setup(gun: t0 + 1))
            let p = pin.moved(-1, towards: 0).moved(50, towards: 90)
            s.apply(.fix(Fix(t: t0 + 1, rx: t0 + 1, lat: p.lat, lon: p.lon, hAcc: accuracy, sog: 0)))
            XCTAssertEqual(s.startResult, expected)
        }
    }

    func testSync() {
        func synced(_ left: Double) -> Double { var s = setup(gun: t0 + left); s.syncToMinute(at: t0); return s.gun! - t0 }
        XCTAssertEqual(synced(238), 240)
        XCTAssertEqual(synced(245), 240)
        XCTAssertEqual(synced(-5), -5, "not after the gun")
    }

    func testCues() {
        var heard: [Int: StartCue] = [:]
        var left = 300.02
        while left > -3 {
            let next = left - 0.05
            if let c = StartCue.between(left, next) { XCTAssertNil(heard[Int(ceil(left)) - 1]); heard[Int(ceil(left)) - 1] = c }
            left = next
        }
        XCTAssertEqual(heard[0], .gun)
        XCTAssertEqual(Set(heard.filter { $0.value == .minute }.keys), [300, 240, 180, 120, 60])
        XCTAssertEqual(Set(heard.filter { $0.value == .tick }.keys), Set(1...10).union([20, 30]))
        XCTAssertNil(StartCue.between(70, 0), "a jump makes no late sound")
    }

    func testStartIsExported() throws {
        let demo = DemoSession.start(startedAt: t0)
        let gpx = Exporter.gpx(demo)
        XCTAssertEqual(gpx.components(separatedBy: "<wpt ").count - 1, 2)
        XCTAssertLessThan(gpx.range(of: "<wpt ")!.lowerBound, gpx.range(of: "<trk>")!.lowerBound)
        let rows = Exporter.csv(demo).split(separator: "\n").map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
        XCTAssertTrue(rows.allSatisfy { $0.count == rows[0].count })
        XCTAssertEqual(rows[1][rows[0].firstIndex(of: "time_to_gun_s")!], "59.4")
        XCTAssertFalse(rows[1][rows[0].firstIndex(of: "distance_to_line_m")!].isEmpty)
        let store = try SessionStore(directory: dir)
        try store.add(demo)
        XCTAssertEqual(try store.load(demo.header.id), demo)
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
