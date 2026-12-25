import NaKojaCore
import SwiftUI

/// One recording: replay, rename and export.
struct SessionView: View {
    let id: UUID
    let library: Library

    @State private var name = ""
    @State private var replay: Replay?
    @State private var failed = false
    @State private var playing = false
    @State private var speed = 10.0
    @State private var exporting = false
    @State private var shared: SharedFile?

    struct SharedFile: Identifiable { let url: URL; var id: URL { url } }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder).submitLabel(.done)
                    .onSubmit { Task { await library.rename(id, to: name) } }
                Menu("Export", systemImage: "square.and.arrow.up") {
                    ForEach(ExportFormat.allCases, id: \.self) { format in
                        Button(format.rawValue.uppercased()) { export(format) }
                    }
                }
                .buttonStyle(.bordered).disabled(exporting)
            }
            .disabled(replay == nil)
            if let replay {
                Instruments(state: replay.state, now: replay.now)
                controls(replay)
            } else if failed {
                ContentUnavailableView("This recording could not be read", systemImage: "exclamationmark.triangle")
            } else {
                ProgressView("Loading").frame(maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 8)
        .ignoresSafeArea(.keyboard)
        .navigationTitle("Replay").navigationBarTitleDisplayMode(.inline)
        .task {
            guard replay == nil else { return }
            guard let session = await library.load(id) else { failed = true; return }
            name = session.header.name
            replay = await Task.detached { Replay(session) }.value
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-smokeTest") { playing = true }
            #endif
        }
        .task(id: playing) {
            guard playing else { return }
            var last = ContinuousClock.now
            while !Task.isCancelled, let r = replay, !r.isFinished {
                try? await Task.sleep(for: .milliseconds(100))
                let now = ContinuousClock.now
                let step = (now - last) / .seconds(1) * speed
                last = now
                replay?.seek(to: (replay?.position ?? 0) + step)
            }
            if replay?.isFinished == true { playing = false }
        }
        .sheet(item: $shared) { ShareSheet(url: $0.url) }
    }

    private func controls(_ replay: Replay) -> some View {
        VStack(spacing: 12) {
            Slider(value: .init(get: { replay.position }, set: { self.replay?.seek(to: $0) }),
                   in: 0...max(replay.duration, 1))
                .accessibilityLabel("Position")
            HStack {
                Button(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill") {
                    if replay.isFinished { self.replay?.seek(to: 0) }
                    playing.toggle()
                }
                .buttonStyle(.borderedProminent)
                Text(Format.duration(replay.position)).font(.headline).monospacedDigit()
                Picker("Speed", selection: $speed) {
                    ForEach([1.0, 10, 60], id: \.self) { Text("\(Int($0))×").tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
    }

    private func export(_ format: ExportFormat) {
        exporting = true
        Task {
            await library.rename(id, to: name) // so the export carries an unsubmitted edit
            if let url = await library.export(id, as: format) { shared = SharedFile(url: url) }
            exporting = false
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
