import CoreLocation
import NaKojaCore
import SwiftUI

struct RecordView: View {
    let recorder: Recorder
    @State private var confirmStop = false

    var body: some View {
        // The clock keeps ticking even if the sensors go quiet, so stale readings blank themselves.
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let now = context.date.timeIntervalSince1970
            ScrollView {
                VStack(spacing: 20) {
                    SensorStatus(state: recorder.state, now: now)
                    warnings
                    Readouts(state: recorder.state, now: now, elapsed: recorder.recording.map { now - $0.startedAt })
                    button
                }
                .padding()
            }
        }
        .background(.black)
        .confirmationDialog("Stop recording?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop and save", role: .destructive) { Task { await recorder.stop() } }
            Button("Keep recording", role: .cancel) {}
        }
    }

    private var button: some View {
        Button {
            if recorder.isRecording { confirmStop = true } else {
                recorder.start(name: "Sail " + Format.date(Date().timeIntervalSince1970))
            }
        } label: {
            Text(recorder.isSaving ? "SAVING" : recorder.isRecording ? "STOP" : "START RECORDING")
                .font(.title.bold()).frame(maxWidth: .infinity, minHeight: 64)
        }
        .buttonStyle(.borderedProminent)
        .tint(recorder.isRecording ? .red : .green)
        .disabled(recorder.isSaving)
    }

    @ViewBuilder private var warnings: some View {
        if let problem = recorder.problem { warning(problem) }
        if recorder.authorization == .denied || recorder.authorization == .restricted {
            warning("Location is off for Na Koja. Turn it on in Settings.")
            settingsLink
        } else if !recorder.isPrecise {
            warning("Precise Location is off, so tracks will be useless. Turn it on in Settings.")
            settingsLink
        }
    }

    private var settingsLink: some View {
        Link("Open Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.black).padding(12).frame(maxWidth: .infinity)
            .background(.orange, in: .rect(cornerRadius: 10))
    }
}
