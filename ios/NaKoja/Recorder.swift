import CoreLocation
import CoreMotion
import NaKojaCore
import Observation
import UIKit

/// Reads the phone's sensors, keeps the live readings and writes the recording.
@MainActor @Observable
final class Recorder: NSObject {
    /// Not observed: it changes ten times a second and the screen reads it on its own clock.
    @ObservationIgnored private(set) var state: InstrumentState
    private(set) var calibration: Calibration
    /// Set by the crew tapping an alert away; a new gun time clears it.
    var dismissedResult: StartResult?
    private(set) var recording: SessionHeader?
    private(set) var isSaving = false
    private(set) var problem: String?
    private(set) var authorization = CLAuthorizationStatus.notDetermined
    private(set) var isPrecise = true
    private(set) var temperature = ProcessInfo.ThermalState.nominal

    var isRecording: Bool { recording != nil }

    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored private let location = CLLocationManager()
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private var gate = FixGate(startedAt: Date().timeIntervalSince1970)
    @ObservationIgnored private var file: RecordingFile?
    @ObservationIgnored private var sensorsOn = false

    /// Gravity readings being averaged while the crew sets zero heel.
    @ObservationIgnored private var levelSamples: [[Double]]?

    private static let motionHz = 10.0
    private static let calibrationKey = "calibration"
    private static let startKey = "start"
    @ObservationIgnored private let sounds = StartSounds()
    @ObservationIgnored private var cueTimer: Timer?
    @ObservationIgnored private var lastTimeToGun: Double?

    init(store: SessionStore) {
        self.store = store
        let saved = UserDefaults.standard.data(forKey: Self.calibrationKey)
            .flatMap { try? JSONDecoder().decode(Calibration.self, from: $0) } ?? Calibration()
        calibration = saved
        // Pings and the countdown survive a restart of the app, but not until the next day.
        let start = UserDefaults.standard.data(forKey: Self.startKey)
            .flatMap { try? JSONDecoder().decode(StartSetup.self, from: $0) }
            .flatMap { Self.now - $0.t < 6 * 3600 ? $0 : nil } ?? StartSetup()
        state = InstrumentState(calibration: saved, start: start)
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        location.distanceFilter = kCLDistanceFilterNone
        location.activityType = .otherNavigation
        location.pausesLocationUpdatesAutomatically = false
        location.headingFilter = 1
        motion.deviceMotionUpdateInterval = 1 / Self.motionHz
        motion.gyroUpdateInterval = 1 / Self.motionHz
        motion.magnetometerUpdateInterval = 1 / Self.motionHz
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.noteTemperature() }
        }
        runCues()
    }

    // MARK: Sensors

    func startSensors() {
        if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
        guard !sensorsOn else { return }
        sensorsOn = true
        location.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { location.startUpdatingHeading() }
        startMotion()
        noteTemperature()
    }

    func stopSensors() {
        sensorsOn = false
        location.stopUpdatingLocation()
        location.stopUpdatingHeading()
        motion.stopDeviceMotionUpdates()
        motion.stopGyroUpdates()
        motion.stopMagnetometerUpdates()
    }

    private func startMotion() {
        guard motion.isDeviceMotionAvailable else { return }
        let north = CMMotionManager.availableAttitudeReferenceFrames().contains(.xMagneticNorthZVertical)
        // Kept beside the processed readings; see InstrumentState for why.
        motion.startGyroUpdates()
        motion.startMagnetometerUpdates()
        let sensors = motion
        motion.startDeviceMotionUpdates(using: north ? .xMagneticNorthZVertical : .xArbitraryZVertical,
                                        to: .main) { [weak self] m, _ in
            guard let m else { return }
            // Motion is stamped in seconds since boot; convert to clock time.
            let age = ProcessInfo.processInfo.systemUptime - m.timestamp
            func r(_ v: Double) -> Double { (v * 1e5).rounded() / 1e5 }
            let q = m.attitude.quaternion
            let b = m.magneticField
            let gyro = sensors.gyroData?.rotationRate, field = sensors.magnetometerData?.magneticField
            let record = Motion(
                t: Self.now - age,
                g: [r(m.gravity.x), r(m.gravity.y), r(m.gravity.z)],
                a: [r(m.userAcceleration.x), r(m.userAcceleration.y), r(m.userAcceleration.z)],
                r: [r(m.rotationRate.x), r(m.rotationRate.y), r(m.rotationRate.z)],
                q: north ? [r(q.w), r(q.x), r(q.y), r(q.z)] : nil,
                b: b.accuracy == .uncalibrated ? nil : [r(b.field.x), r(b.field.y), r(b.field.z)],
                rawGyro: gyro.map { [r($0.x), r($0.y), r($0.z)] },
                rawField: field.map { [r($0.x), r($0.y), r($0.z)] })
            MainActor.assumeIsolated { self?.receive(.motion(record)) }
        }
    }

    /// iOS dims the screen when hot and shuts down when hotter, so warn while there is time to shade it.
    private func noteTemperature() {
        temperature = ProcessInfo.processInfo.thermalState
        let name = switch temperature {
        case .nominal: "normal"
        case .fair: "warm"
        case .serious: "hot"
        case .critical: "critical"
        @unknown default: "unknown"
        }
        file?.append(.event(Event(t: Self.now, type: Event.thermal, note: name)))
    }

    private func receive(_ record: LogRecord) {
        if case .fix(let f) = record, !gate.accepts(f) { return }
        if case .motion(let m) = record { levelSamples?.append(m.g) }
        let before = state.startResult, crossings = state.untimedCrossings
        state.apply(record)
        file?.append(record)
        if state.untimedCrossings > crossings, UserDefaults.standard.string(forKey: Setting.page) == Page.start.rawValue {
            sounds.playCrossing()
        }
        if let result = state.startResult, result != before {
            sounds.play(result)
            clearAlert(result)
            file?.append(.event(Event(t: Self.now, type: result.rawValue)))
        }
    }

    // MARK: Calibration

    /// Averages five seconds with the boat upright. False if that gave nothing usable.
    func setLevel() async -> Bool {
        levelSamples = []
        try? await Task.sleep(for: .seconds(5))
        let level = Calibration.level(from: levelSamples ?? [])
        levelSamples = nil
        guard let level else { return false }
        calibrate { $0.level = level; $0.levelledAt = Self.now }
        return true
    }

    func setHeadingOffset(_ offset: Double) {
        calibrate { $0.headingOffset = offset }
    }

    func setBow(ahead: Double, phoneToStarboard: Double) {
        calibrate { $0.bowAhead = ahead; $0.phoneToStarboard = phoneToStarboard }
    }

    func setOnFoot(_ on: Bool) { calibrate { $0.onFoot = on } }
    func testAlarm() { sounds.play(StartResult.ocs) }

    private func calibrate(_ change: (inout Calibration) -> Void) {
        var c = calibration
        change(&c)
        c.t = Self.now
        calibration = c
        UserDefaults.standard.set(try? JSONEncoder().encode(c), forKey: Self.calibrationKey)
        // Written into the recording too, so replay and export switch at the same moment.
        receive(.calibration(c))
    }

    // MARK: Start

    /// OCS stays until the boat is back or the crew taps it. The others get out of the way.
    private func clearAlert(_ result: StartResult) {
        guard result != .ocs else { return }
        let gun = state.start.gun
        Task {
            try? await Task.sleep(for: .seconds(result == .close ? 10 : 5))
            if state.startResult == result, state.start.gun == gun { dismissedResult = result }
        }
    }

    func setEnd(_ end: LineEnd, _ point: GeoPoint) { changeStart { $0[end] = point } }
    func swapEnds() { changeStart { ($0.pin, $0.boat) = ($0.boat, $0.pin) } }
    func clearLine() { changeStart { $0.pin = nil; $0.boat = nil } }
    func startCountdown(minutes: Double) { changeStart { $0.gun = Self.now + minutes * 60 } }
    func cancelCountdown() { changeStart { $0.gun = nil } }
    func syncGun() { changeStart { $0.syncToMinute(at: Self.now) } }
    func adjustGun(by seconds: Double) { changeStart { if let gun = $0.gun { $0.gun = gun + seconds } } }

    private func changeStart(_ change: (inout StartSetup) -> Void) {
        var s = state.start
        change(&s)
        if s.gun != state.start.gun { dismissedResult = nil }
        s.t = Self.now
        UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: Self.startKey)
        receive(.start(s))
        runCues()
    }

    /// Watches the clock closely while there is a gun to come.
    private func runCues() {
        cueTimer?.invalidate()
        cueTimer = nil
        lastTimeToGun = nil
        guard let left = state.timeToGun(at: Self.now), left > 0 else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkCue() }
        }
        RunLoop.main.add(timer, forMode: .common) // keeps beeping while a menu is open
        cueTimer = timer
    }

    private func checkCue() {
        guard let left = state.timeToGun(at: Self.now) else { return }
        if let before = lastTimeToGun, let cue = StartCue.between(before, left) { sounds.play(cue) }
        lastTimeToGun = left
        if left <= 0 { cueTimer?.invalidate(); cueTimer = nil }
    }

    // MARK: Recording

    func start(name: String) {
        guard recording == nil, !isSaving else { return }
        let header = SessionHeader(
            name: name, startedAt: Self.now, device: "\(Self.model) iOS \(UIDevice.current.systemVersion)",
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")
        do {
            file = try RecordingFile(url: store.recordingURL(header.id), header: header) { [weak self] message in
                Task { @MainActor in self?.problem = message }
            }
        } catch {
            problem = "Could not start recording: \(error.localizedDescription)"
            return
        }
        problem = nil
        var setup = state.start
        setup.t = header.startedAt
        state = InstrumentState(calibration: calibration, start: setup)
        var inUse = calibration
        inUse.t = header.startedAt
        file?.append(.calibration(inUse))
        file?.append(.start(setup))
        gate = FixGate(startedAt: header.startedAt)
        recording = header
        startSensors()
        noteTemperature()
        location.allowsBackgroundLocationUpdates = true
        location.showsBackgroundLocationIndicator = true
    }

    func stop() async {
        guard recording != nil, let file else { return }
        receive(.event(Event(t: Self.now, type: Event.stop)))
        self.file = nil
        isSaving = true
        location.allowsBackgroundLocationUpdates = false
        await file.finish()
        recording = nil
        isSaving = false
        if UIApplication.shared.applicationState == .background { stopSensors() }
    }

    nonisolated static var now: Double { Date().timeIntervalSince1970 }

    private static var model: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

// Core Location calls its delegate on the thread that created the manager: the main one.
extension Recorder: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let received = Self.now
        let fixes = locations.map { l in
            // Core Location uses negative values for "unknown". A reading without an accuracy is kept.
            func known(_ v: Double) -> Double? { v >= 0 ? v : nil }
            return Fix(t: l.timestamp.timeIntervalSince1970, rx: received,
                       lat: l.coordinate.latitude, lon: l.coordinate.longitude, hAcc: l.horizontalAccuracy,
                       alt: l.verticalAccuracy > 0 ? l.altitude : nil,
                       sog: known(l.speed), sogAcc: known(l.speedAccuracy),
                       cog: known(l.course), cogAcc: known(l.courseAccuracy))
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-smokeTest"), let l = locations.last {
            let raw = "speed \(l.speed) ±\(l.speedAccuracy), course \(l.course) ±\(l.courseAccuracy)"
            try? Data(raw.utf8).write(to: .documentsDirectory.appending(path: "raw-location.txt"))
        }
        #endif
        MainActor.assumeIsolated { fixes.forEach { receive(.fix($0)) } }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading h: CLHeading) {
        guard h.headingAccuracy >= 0 else { return }
        let record = Heading(t: h.timestamp.timeIntervalSince1970, mag: h.magneticHeading,
                             tru: h.trueHeading >= 0 ? h.trueHeading : nil, acc: h.headingAccuracy)
        MainActor.assumeIsolated { receive(.heading(record)) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        let precise = manager.accuracyAuthorization == .fullAccuracy
        MainActor.assumeIsolated {
            authorization = status
            isPrecise = precise
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // A missing fix already shows as "no GPS"; Core Location keeps trying by itself.
    }

    nonisolated func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool {
        // Never cover the readings during a race.
        MainActor.assumeIsolated { !isRecording }
    }
}

/// Does the file work off the main thread, in order.
final class RecordingFile: @unchecked Sendable {
    private let queue = DispatchQueue(label: "recording-file", qos: .userInitiated)
    private let writer: SessionWriter
    private let onProblem: @Sendable (String?) -> Void
    private var lastFlush = 0.0
    private var lastSync = 0.0
    private var failing = false

    init(url: URL, header: SessionHeader, onProblem: @escaping @Sendable (String?) -> Void) throws {
        writer = try SessionWriter(url: url, header: header)
        self.onProblem = onProblem
    }

    func append(_ record: LogRecord) {
        queue.async { [self] in
            try? writer.append(record) // throws only for a non-finite sensor value, which is dropped
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastFlush >= 0.9 else { return }
            lastFlush = now
            let sync = now - lastSync >= 10
            if sync { lastSync = now }
            attempt { try writer.flush(sync: sync) }
        }
    }

    func finish() async {
        await withCheckedContinuation { done in
            queue.async { [self] in
                attempt { try writer.close() }
                done.resume()
            }
        }
    }

    private func attempt(_ work: () throws -> Void) {
        do {
            try work()
            if failing { failing = false; onProblem(nil) }
        } catch {
            failing = true
            onProblem("Not saving: \(error.localizedDescription)")
        }
    }
}
