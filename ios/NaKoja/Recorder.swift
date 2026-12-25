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
    private(set) var recording: SessionHeader?
    private(set) var isSaving = false
    private(set) var problem: String?
    private(set) var authorization = CLAuthorizationStatus.notDetermined
    private(set) var isPrecise = true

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

    init(store: SessionStore) {
        self.store = store
        let saved = UserDefaults.standard.data(forKey: Self.calibrationKey)
            .flatMap { try? JSONDecoder().decode(Calibration.self, from: $0) } ?? Calibration()
        calibration = saved
        state = InstrumentState(calibration: saved)
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        location.distanceFilter = kCLDistanceFilterNone
        location.activityType = .otherNavigation
        location.pausesLocationUpdatesAutomatically = false
        location.headingFilter = 1
        motion.deviceMotionUpdateInterval = 1 / Self.motionHz
    }

    // MARK: Sensors

    func startSensors() {
        if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
        guard !sensorsOn else { return }
        sensorsOn = true
        location.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { location.startUpdatingHeading() }
        startMotion()
    }

    func stopSensors() {
        sensorsOn = false
        location.stopUpdatingLocation()
        location.stopUpdatingHeading()
        motion.stopDeviceMotionUpdates()
    }

    private func startMotion() {
        guard motion.isDeviceMotionAvailable else { return }
        let north = CMMotionManager.availableAttitudeReferenceFrames().contains(.xMagneticNorthZVertical)
        motion.startDeviceMotionUpdates(using: north ? .xMagneticNorthZVertical : .xArbitraryZVertical,
                                        to: .main) { [weak self] m, _ in
            guard let m else { return }
            // Motion is stamped in seconds since boot; convert to clock time.
            let age = ProcessInfo.processInfo.systemUptime - m.timestamp
            func r(_ v: Double) -> Double { (v * 1e5).rounded() / 1e5 }
            let q = m.attitude.quaternion
            let record = Motion(
                t: Self.now - age,
                g: [r(m.gravity.x), r(m.gravity.y), r(m.gravity.z)],
                a: [r(m.userAcceleration.x), r(m.userAcceleration.y), r(m.userAcceleration.z)],
                r: [r(m.rotationRate.x), r(m.rotationRate.y), r(m.rotationRate.z)],
                q: north ? [r(q.w), r(q.x), r(q.y), r(q.z)] : nil)
            MainActor.assumeIsolated { self?.receive(.motion(record)) }
        }
    }

    private func receive(_ record: LogRecord) {
        if case .fix(let f) = record, !gate.accepts(f) { return }
        if case .motion(let m) = record { levelSamples?.append(m.g) }
        state.apply(record)
        file?.append(record)
    }

    // MARK: Calibration

    /// Averages five seconds with the boat upright. False if that gave nothing usable.
    func setLevel() async -> Bool {
        levelSamples = []
        try? await Task.sleep(for: .seconds(5))
        let level = Calibration.level(from: levelSamples ?? [])
        levelSamples = nil
        guard let level else { return false }
        save(Calibration(t: Self.now, level: level, levelledAt: Self.now, headingOffset: calibration.headingOffset))
        return true
    }

    func setHeadingOffset(_ offset: Double) {
        save(Calibration(t: Self.now, level: calibration.level, levelledAt: calibration.levelledAt,
                         headingOffset: offset))
    }

    private func save(_ c: Calibration) {
        calibration = c
        UserDefaults.standard.set(try? JSONEncoder().encode(c), forKey: Self.calibrationKey)
        // Written into the recording too, so replay and export switch at the same moment.
        receive(.calibration(c))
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
        state = InstrumentState(calibration: calibration)
        var inUse = calibration
        inUse.t = header.startedAt
        file?.append(.calibration(inUse))
        gate = FixGate(startedAt: header.startedAt)
        recording = header
        startSensors()
        location.allowsBackgroundLocationUpdates = true
        location.showsBackgroundLocationIndicator = true
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func stop() async {
        guard recording != nil, let file else { return }
        receive(.event(Event(t: Self.now, type: Event.stop)))
        self.file = nil
        isSaving = true
        location.allowsBackgroundLocationUpdates = false
        UIApplication.shared.isIdleTimerDisabled = false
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
