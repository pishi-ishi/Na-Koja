#if DEBUG
import Foundation
import NaKojaCore

/// Run by CI in the Simulator: records real Core Location updates, exports them, then opens a replay.
enum SmokeTest {
    @MainActor
    static func run(recorder: Recorder, library: Library, show: (MainView.Sheet?, Bool) -> Void) async {
        recorder.start(name: "Smoke test")
        guard let id = recorder.recording?.id else { return }
        // The simulated boat goes north at 3 m/s. Lay a line it will be over at the gun.
        for _ in 0..<60 where recorder.state.bowPosition(at: Recorder.now) == nil { try? await Task.sleep(for: .milliseconds(500)) }
        guard let bow = recorder.state.bowPosition(at: Recorder.now) else { return }
        UserDefaults.standard.set(Page.start.rawValue, forKey: Setting.page)
        let gunIn = 25.0
        let middle = bow.moved(3 * gunIn - 12, towards: 0)
        recorder.setEnd(.pin, middle.moved(50, towards: 270))
        recorder.setEnd(.boat, middle.moved(50, towards: 90))
        recorder.startCountdown(minutes: gunIn / 60)
        await photograph("start")
        while (recorder.state.timeToGun(at: Recorder.now) ?? 0) > -3 { try? await Task.sleep(for: .milliseconds(200)) }
        await photograph("ocs")
        await recorder.stop()
        recorder.cancelCountdown()
        await photograph("no-timer")
        for format in ExportFormat.allCases {
            _ = await library.export(id, as: format, to: .documentsDirectory)
        }
        if let demo = await library.addDemo() {
            show(.session(demo.beat), false)
            try? await Task.sleep(for: .seconds(6))
            await photograph("replay")
            show(.session(demo.beat), true)
            await photograph("replay-night")
            for (sheet, name) in [(MainView.Sheet.session(demo.start), "replay-start"), (.races, "races"), (.calibrate, "calibrate")] {
                // A cover must go before the next one can come.
                show(nil, false)
                try? await Task.sleep(for: .seconds(1))
                show(sheet, false)
                await photograph(name)
            }
        }
        try? Data().write(to: .documentsDirectory.appending(path: "smoke-done"))
    }

    /// Asks ci/smoke.sh for a screenshot and waits until it has been taken.
    @MainActor
    private static func photograph(_ name: String) async {
        try? await Task.sleep(for: .seconds(2))
        let request = URL.documentsDirectory.appending(path: "photograph-" + name)
        try? Data().write(to: request)
        for _ in 0..<300 where FileManager.default.fileExists(atPath: request.path) {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }
}
#endif
