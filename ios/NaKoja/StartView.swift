import NaKojaCore
import SwiftUI

/// Start readings: countdown, distance to line, and speed with heading. Used live and in replay.
struct StartReadouts: View {
    let state: InstrumentState
    let now: Double
    @AppStorage(Setting.magnetic) private var magnetic = Setting.magneticDefault

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height - 16
            VStack(spacing: 8) {
                countdown.frame(height: height * 0.32)
                distance.frame(height: height * 0.48)
                HStack(spacing: 8) {
                    Box(title: "SOG", corner: "kn") {
                        BigNumber(state.sogKnots(at: now).map { String(format: "%.1f", $0) } ?? "-.-")
                    }
                    Box(title: "HEADING", corner: magnetic ? "°M" : "°T") {
                        BigNumber((magnetic ? state.headingMagnetic(at: now) : state.headingTrue(at: now)).map(Format.bearing) ?? "---")
                    }
                }
                .frame(height: height * 0.20)
            }
        }
    }

    private var countdown: some View {
        let left = state.timeToGun(at: now)
        return Box(title: left.map { $0 > 0 ? "TO START" : "SINCE START" } ?? "TIMER OFF", corner: "") {
            if let left {
                BigNumber(Format.countdown(left))
            } else {
                Text("NO OCS ALARM\nuntil you start the timer")
                    .font(.system(size: 28, weight: .bold)).multilineTextAlignment(.center)
                    .minimumScaleFactor(0.5).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var distance: some View {
        let reading = state.lineReading(at: now)
        let over = (reading?.distance ?? 0) < 0
        return Box(title: over ? "OVER THE LINE" : "TO LINE", corner: "m") {
            BigNumber(reading.map { String(format: "%.0f", abs($0.distance)) } ?? "--")
                .foregroundStyle(over ? .red : .primary)
            Text(note(reading)).font(.system(size: 18, weight: .semibold))
            HStack {
                Text("LINE IN \(reading?.timeToLine.map { $0 < 600 ? "\(Int($0.rounded())) s" : "--" } ?? "--")")
                Spacer()
                burn
            }
            .font(.system(size: 24, weight: .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        }
    }

    @ViewBuilder private var burn: some View {
        if let burn = state.timeToBurn(at: now), burn > -600 {
            let s = Int(burn.rounded())
            Text(s >= 0 ? "BURN \(s) s" : "LATE \(-s) s").foregroundStyle(s >= 0 ? Color.blue : .orange)
        } else {
            Text("BURN --")
        }
    }

    private func note(_ reading: LineReading?) -> String {
        guard let line = state.start.line else {
            return state.start.pin == nil && state.start.boat == nil ? "Ping both ends of the line"
                : state.start.pin == nil ? "Ping the pin end"
                : state.start.boat == nil ? "Ping the boat end" : "Ends are too close together: ping again"
        }
        guard let reading else { return "Waiting for GPS and heading" }
        switch reading.beyond {
        case .pin: return "OUTSIDE THE PIN END"
        case .boat: return "OUTSIDE THE BOAT END"
        case nil: return "Line \(Int(line.length.rounded())) m · GPS ±\(Int((state.fix?.hAcc ?? 0).rounded())) m\(state.calibration.onFoot == true ? " · ON FOOT" : "")"
        }
    }
}

/// The start screen's buttons.
struct StartControls: View {
    let recorder: Recorder
    let now: Double
    @State private var replacing: Ping?
    @State private var failed = false

    private struct Ping { let end: LineEnd; let point: GeoPoint }

    var body: some View {
        let left = recorder.state.timeToGun(at: now)
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if left == nil {
                    button("START 5:00", .blue) { recorder.startCountdown(minutes: 5) }
                } else if let left, left > 0 {
                    button("−1", .gray) { recorder.adjustGun(by: -60) }.disabled(left <= 60)
                    button("SYNC", .blue) { recorder.syncGun() }
                    button("+1", .gray) { recorder.adjustGun(by: 60) }
                    button("STOP", .gray) { recorder.cancelCountdown() }
                } else {
                    button("RESET TIMER", .gray) { recorder.cancelCountdown() }
                }
            }
            HStack(spacing: 8) {
                pingButton(.pin, "PIN")
                Menu {
                    Button("Practice: 1 minute to start", systemImage: "timer") { recorder.startCountdown(minutes: 1) }
                    Button("Test OCS alarm", systemImage: "speaker.wave.3") { recorder.testAlarm() }
                    Button("Swap ends", systemImage: "arrow.left.arrow.right") { recorder.swapEnds() }
                    Button("Clear line", systemImage: "trash", role: .destructive) { recorder.clearLine() }
                } label: {
                    Image(systemName: "ellipsis").font(.title2.bold()).frame(width: 48, height: 52)
                }
                .tint(.primary).accessibilityLabel("Line options")
                pingButton(.boat, "BOAT")
            }
        }
        .confirmationDialog("Replace the \(replacing?.end == .pin ? "pin" : "boat") end?",
                            isPresented: .init(get: { replacing != nil }, set: { if !$0 { replacing = nil } }),
                            titleVisibility: .visible, presenting: replacing) { ping in
            // The position was taken when the button was pressed, so answering slowly costs nothing.
            Button("Use the new position") { recorder.setEnd(ping.end, ping.point) }
            Button("Keep the old one", role: .cancel) {}
        }
        .alert("Can't ping yet", isPresented: $failed) {} message: {
            Text("It needs a GPS fix within 20 m, and either a heading or some speed.")
        }
    }

    private func pingButton(_ end: LineEnd, _ name: String) -> some View {
        let isSet = recorder.state.start[end] != nil
        return button(isSet ? "\(name) ✓" : "PING \(name)", isSet ? .green : .orange) {
            guard let point = recorder.state.bowPosition(at: Recorder.now) else { failed = true; return }
            if isSet { replacing = Ping(end: end, point: point) } else { recorder.setEnd(end, point) }
        }
    }

    private func button(_ title: String, _ color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 20, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
                .foregroundStyle(color == .orange || color == .green ? .black : .white)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(color, in: .rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }
}

/// Covers the screen when it matters whether the boat was over at the gun.
struct StartAlert: View {
    let state: InstrumentState
    let now: Double
    let dismiss: () -> Void

    var body: some View {
        if let (title, detail, color) = content {
            Button(action: dismiss) {
                VStack(spacing: 16) {
                    Text(title).font(.system(size: 110, weight: .black)).lineLimit(1).minimumScaleFactor(0.3)
                    Text(detail).font(.system(size: 34, weight: .bold)).multilineTextAlignment(.center)
                    Text("Tap to dismiss").font(.headline)
                }
                .foregroundStyle(.black).padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(color)
            }
            .buttonStyle(.plain)
        }
    }

    private var content: (String, String, Color)? {
        let distance = state.lineReading(at: now)?.distance
        switch state.startResult {
        case .ocs:
            let place = distance.map { $0 < 0 ? "\(Int((-$0).rounded())) m over" : "Nearly: keep going back" } ?? "No GPS"
            return ("OCS", "Go back\n\(place)", .red)
        case .close:
            return ("CLOSE", "Within GPS error of the line.\nWatch the committee boat.", .orange)
        case .returned:
            return ("CLEAR", "Back behind the line", .green)
        case .clear, nil:
            return nil
        }
    }
}
