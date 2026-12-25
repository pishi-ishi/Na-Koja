#if DEBUG
import Foundation
import NaKojaCore

/// Run by CI in the Simulator: records real Core Location updates, exports them, then opens a replay.
enum SmokeTest {
    @MainActor
    static func run(recorder: Recorder, library: Library, show: (MainView.Sheet?, Bool) -> Void) async {
        recorder.start(name: "Smoke test")
        guard let id = recorder.recording?.id else { return }
        try? await Task.sleep(for: .seconds(20))
        await recorder.stop()
        for format in ExportFormat.allCases {
            _ = await library.export(id, as: format, to: .documentsDirectory)
        }
        if let demo = await library.addDemo() {
            show(.session(demo), false)
            try? await Task.sleep(for: .seconds(6))
            await photograph("replay")
            show(.session(demo), true)
            await photograph("replay-night")
        }
        for (sheet, name) in [(MainView.Sheet.races, "races"), (.calibrate, "calibrate")] {
            // A cover must go before the next one can come.
            show(nil, false)
            try? await Task.sleep(for: .seconds(1))
            show(sheet, false)
            await photograph(name)
        }
        try? Data().write(to: .documentsDirectory.appending(path: "smoke-done"))
    }

    /// Asks ci/smoke.sh for a screenshot and waits until it has been taken.
    @MainActor
    private static func photograph(_ name: String) async {
        try? await Task.sleep(for: .seconds(2))
        let request = URL.documentsDirectory.appending(path: "photograph-" + name)
        try? Data().write(to: request)
        for _ in 0..<100 where FileManager.default.fileExists(atPath: request.path) {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }
}
#endif
