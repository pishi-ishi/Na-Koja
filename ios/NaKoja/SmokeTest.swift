#if DEBUG
import Foundation
import NaKojaCore

/// Run by CI in the Simulator: records real Core Location updates, exports them, then opens a replay.
enum SmokeTest {
    @MainActor
    static func run(recorder: Recorder, library: Library, open: (UUID) -> Void) async {
        recorder.start(name: "Smoke test")
        guard let id = recorder.recording?.id else { return }
        try? await Task.sleep(for: .seconds(20))
        await recorder.stop()
        for format in ExportFormat.allCases {
            _ = await library.export(id, as: format, to: .documentsDirectory)
        }
        if let demo = await library.addDemo() { open(demo) }
        try? Data().write(to: .documentsDirectory.appending(path: "smoke-done"))
    }
}
#endif
