import SwiftUI
import NaKojaCore

@main
struct NaKojaApp: App {
    @State private var recorder: Recorder
    @State private var library: Library
    @State private var tab = Tab.record
    @State private var path: [UUID] = []
    @Environment(\.scenePhase) private var phase

    enum Tab { case record, races }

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
            TabView(selection: $tab) {
                RecordView(recorder: recorder)
                    .tabItem { Label("Record", systemImage: "record.circle") }.tag(Tab.record)
                RacesView(library: library, recorder: recorder, path: $path)
                    .tabItem { Label("Races", systemImage: "list.bullet") }.tag(Tab.races)
            }
            .preferredColorScheme(.dark)
            .onChange(of: phase, initial: true) { _, phase in
                switch phase {
                case .active: recorder.startSensors()
                case .background: if !recorder.isRecording { recorder.stopSensors() }
                default: break
                }
            }
            #if DEBUG
            .task {
                guard ProcessInfo.processInfo.arguments.contains("-smokeTest") else { return }
                await SmokeTest.run(recorder: recorder, library: library) { id in tab = .races; path = [id] }
            }
            #endif
        }
    }
}
