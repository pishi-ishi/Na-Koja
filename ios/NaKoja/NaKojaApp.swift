import SwiftUI
import NaKojaCore

@main
struct NaKojaApp: App {
    @State private var recorder: Recorder
    @State private var library: Library
    @State private var sheet: MainView.Sheet?
    @AppStorage(Setting.night) private var night = false
    @Environment(\.scenePhase) private var phase

    init() {
        do {
            // Documents is visible in the Files app, so recordings can be rescued by hand.
            let store = try SessionStore(directory: .documentsDirectory.appending(path: "Recordings"))
            _recorder = State(initialValue: Recorder(store: store))
            _library = State(initialValue: Library(store: store))
        } catch {
            fatalError("Cannot create the recordings folder: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            MainView(recorder: recorder, library: library, sheet: $sheet)
            .preferredColorScheme(night ? .dark : .light)
            .onChange(of: phase, initial: true) { _, phase in
                switch phase {
                case .active:
                    recorder.startSensors()
                    // An instrument must stay readable, recording or not. iOS only honours
                    // this while the app is on screen.
                    UIApplication.shared.isIdleTimerDisabled = true
                case .background: if !recorder.isRecording { recorder.stopSensors() }
                default: break
                }
            }
            #if DEBUG
            .task {
                guard ProcessInfo.processInfo.arguments.contains("-smokeTest") else { return }
                await SmokeTest.run(recorder: recorder, library: library) { sheet = $0; night = $1 }
            }
            #endif
        }
    }
}
