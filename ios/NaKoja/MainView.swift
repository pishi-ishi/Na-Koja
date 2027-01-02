import CoreLocation
import NaKojaCore
import SwiftUI

/// The screen used on the water: status line and instruments. Everything else is behind the menu.
struct MainView: View {
    let recorder: Recorder
    let library: Library
    @Binding var sheet: Sheet?
    @State private var confirmStop = false
    @AppStorage(Setting.page) private var page = Page.sail
    @AppStorage(Setting.night) private var night = false
    @AppStorage(Setting.magnetic) private var magnetic = Setting.magneticDefault

    enum Sheet: Identifiable, Hashable {
        case races, calibrate, session(UUID)
        var id: Self { self }
    }

    var body: some View {
        // Redraws four times a second: smooth enough to read, easy on the battery. It also
        // keeps ticking when a sensor goes quiet, so stale readings blank themselves.
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            let now = context.date.timeIntervalSince1970
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    menu
                    SensorStatus(state: recorder.state, now: now)
                    Spacer()
                    recordButton(now: now)
                }
                warnings
                PagePicker(page: $page)
                switch page {
                case .sail:
                    Instruments(state: recorder.state, now: now)
                case .start:
                    StartReadouts(state: recorder.state, now: now)
                    StartControls(recorder: recorder, now: now)
                }
            }
            .padding(.horizontal, 8)
            .overlay {
                if recorder.dismissedResult != recorder.state.startResult {
                    StartAlert(state: recorder.state, now: now) { recorder.dismissedResult = recorder.state.startResult }
                }
            }
        }
        .background(Color(.systemBackground))
        .confirmationDialog("Stop recording?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop and save", role: .destructive) { Task { await recorder.stop() } }
            Button("Keep recording", role: .cancel) {}
        }
        .fullScreenCover(item: $sheet) { sheet in
            Group {
                switch sheet {
                case .races: RacesView(library: library, recorder: recorder, path: [])
                case .session(let id): RacesView(library: library, recorder: recorder, path: [id])
                case .calibrate: CalibrationView(recorder: recorder)
                }
            }
            // A cover keeps the colours it opened with unless told itself.
            .preferredColorScheme(night ? .dark : .light)
        }
    }

    private var menu: some View {
        Menu {
            Button("Races and export", systemImage: "list.bullet") { sheet = .races }
            Button("Calibrate", systemImage: "level") { sheet = .calibrate }
            Toggle("Night colours", systemImage: "moon", isOn: $night)
            Toggle("Magnetic bearings", systemImage: "safari", isOn: $magnetic)
        } label: {
            Image(systemName: "line.3.horizontal").font(.title.bold())
                .frame(width: 48, height: 48).contentShape(.rect)
        }
        .tint(.primary)
        .accessibilityLabel("Menu")
    }

    private func recordButton(now: Double) -> some View {
        Button {
            if recorder.isRecording { confirmStop = true } else {
                recorder.start(name: "Sail " + Format.date(Date().timeIntervalSince1970))
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: recorder.isRecording ? "stop.fill" : "record.circle")
                Text(recorder.isSaving ? "SAVING" : recorder.recording.map { Format.duration(now - $0.startedAt) } ?? "RECORD")
                    .monospacedDigit()
            }
            .font(.system(size: 20, weight: .bold)).frame(minHeight: 36)
        }
        .buttonStyle(.borderedProminent)
        .tint(recorder.isRecording ? .red : .blue)
        .disabled(recorder.isSaving)
        .accessibilityLabel(recorder.isRecording ? "Stop recording" : "Start recording")
    }

    @ViewBuilder private var warnings: some View {
        if let problem = recorder.problem { Warning(problem) }
        if recorder.temperature == .serious || recorder.temperature == .critical {
            Warning("PHONE HOT. Shade it or lower the brightness, or it may shut down.")
        }
        if recorder.authorization == .denied || recorder.authorization == .restricted {
            Warning("Location is off for Na Koja. Tap to open Settings.", opensSettings: true)
        } else if !recorder.isPrecise {
            Warning("Precise Location is off, so tracks will be useless. Tap to open Settings.", opensSettings: true)
        }
    }
}

private struct Warning: View {
    let text: String
    let opensSettings: Bool
    @Environment(\.openURL) private var openURL

    init(_ text: String, opensSettings: Bool = false) { self.text = text; self.opensSettings = opensSettings }

    var body: some View {
        Button {
            if opensSettings { openURL(URL(string: UIApplication.openSettingsURLString)!) }
        } label: {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.black).padding(10).frame(maxWidth: .infinity)
                .background(.orange, in: .rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

/// The two instrument pages.
enum Page: String { case sail, start }

struct PagePicker: View {
    @Binding var page: Page

    var body: some View {
        Picker("Page", selection: $page) {
            Text("Sailing").tag(Page.sail)
            Text("Start line").tag(Page.start)
        }
        .pickerStyle(.segmented)
    }
}
