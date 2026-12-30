import NaKojaCore
import SwiftUI

struct CalibrationView: View {
    let recorder: Recorder
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Setting.magnetic) private var magnetic = Setting.magneticDefault
    @State private var measuring = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let now = context.date.timeIntervalSince1970
                let state = recorder.state
                let saved = recorder.calibration
                List {
                    Section {
                        LabeledContent("Heel now", value: state.heel(at: now).map { String(format: "%+.1f°", $0) } ?? "--")
                        LabeledContent("Last zeroed", value: saved.levelledAt.map(Format.date) ?? "Never")
                        Button(measuring ? "Measuring, keep still…" : "Set zero heel") {
                            measuring = true
                            Task {
                                message = await recorder.setLevel()
                                    ? "Heel is zeroed."
                                    : "Couldn't measure. Mount the phone upright with the screen facing aft, then try again."
                                measuring = false
                            }
                        }
                        .disabled(measuring || !state.isMotionLive(at: now))
                    } header: { Text("1. Heel") } footer: {
                        Text("With the phone in its mount and the boat upright in flat water, crew centred. Takes 5 seconds. Redo it whenever the phone is remounted.")
                    }
                    Section {
                        LabeledContent("Heading", value: bearing(magnetic ? state.headingMagnetic(at: now) : state.headingTrue(at: now)))
                        LabeledContent("COG", value: bearing(magnetic ? state.cogMagnetic(at: now) : state.cog(at: now)))
                        let match = state.headingOffsetMatchingCOG(at: now)
                        Button("Match heading to COG") {
                            if let match { recorder.setHeadingOffset(match); message = "Heading now matches COG." }
                        }
                        .disabled(match == nil)
                        Stepper("Correction \(String(format: "%+.0f°", saved.headingOffset))") {
                            recorder.setHeadingOffset(saved.headingOffset + 1)
                        } onDecrement: {
                            recorder.setHeadingOffset(saved.headingOffset - 1)
                        }
                    } header: { Text("2. Heading") } footer: {
                        Text("Motor straight ahead above 2 knots with little wind or current, wait for both numbers to settle, then match. Or step the correction until heading agrees with a bearing you know.")
                    }
                    Section {
                        let ahead = saved.bowAhead ?? Calibration.defaultBowAhead
                        let aside = saved.phoneToStarboard ?? Calibration.defaultPhoneToStarboard
                        Stepper("Phone to bow \(String(format: "%.1f m", ahead))", value: .init(
                            get: { ahead }, set: { recorder.setBow(ahead: $0, phoneToStarboard: aside) }), in: 0...12, step: 0.1)
                        Stepper("Right of centre \(String(format: "%.1f m", aside))", value: .init(
                            get: { aside }, set: { recorder.setBow(ahead: ahead, phoneToStarboard: $0) }), in: -2...2, step: 0.1)
                        Toggle("Testing on foot", isOn: .init(
                            get: { saved.onFoot == true }, set: { recorder.setOnFoot($0) }))
                    } header: { Text("3. Bow position") } footer: {
                        Text("Measure along the boat from the phone to the front of the bow, and from the centreline to the phone. Distance to line is measured from the hull, so every bit counts.\n\nTesting on foot measures from the phone itself and ignores the boat. Turn it off before sailing.")
                    }
                }
                .monospacedDigit()
            }
            .navigationTitle("Calibrate")
            .toolbar { Button("Done") { dismiss() } }
            .alert(message ?? "", isPresented: .init(get: { message != nil }, set: { if !$0 { message = nil } })) {}
        }
    }

    private func bearing(_ v: Double?) -> String { v.map { Format.bearing($0) + (magnetic ? "°M" : "°T") } ?? "--" }
}
