import NaKojaCore
import SwiftUI

struct Reading: View {
    let label: String
    let value: String
    var unit = ""
    var size: CGFloat = 72

    var body: some View {
        VStack(spacing: 0) {
            Text(label).font(.headline).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: size, weight: .bold, design: .rounded)).monospacedDigit()
                Text(unit).font(.title3).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.5)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// The readings, identical for live recording and replay.
struct Readouts: View {
    let state: InstrumentState
    let now: Double
    let elapsed: Double?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 160))], spacing: 16) {
            Reading(label: "SOG", value: state.sogKnots(at: now).map { String(format: "%.1f", $0) } ?? "--", unit: "kn")
            Reading(label: "COG", value: state.cog(at: now).map(Format.bearing) ?? "--")
            Reading(label: "ELAPSED", value: elapsed.map(Format.duration) ?? "--", size: 44)
            Reading(label: "DISTANCE", value: Format.nauticalMiles(state.distance), unit: "NM", size: 44)
        }
    }
}

struct SensorStatus: View {
    let state: InstrumentState
    let now: Double

    var body: some View {
        HStack(spacing: 16) {
            switch state.gpsStatus(at: now) {
            case .none: light("No GPS yet", .orange)
            case .stale: light("GPS lost", .red)
            case .poor: light("GPS weak ±\(accuracy) m", .orange)
            case .good: light("GPS ±\(accuracy) m", .green)
            }
            let live = state.isMotionLive(at: now)
            light(live ? "Motion" : "No motion", live ? .green : .orange)
        }
        .font(.subheadline)
    }

    private var accuracy: Int { Int((state.fix?.hAcc ?? 0).rounded()) }

    private func light(_ text: String, _ color: Color) -> some View {
        Label(text, systemImage: "circle.fill").foregroundStyle(color)
    }
}

enum Format {
    static func bearing(_ degrees: Double) -> String {
        String(format: "%03d°", Int(degrees.rounded()) % 360)
    }
    static func duration(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }
    static func nauticalMiles(_ metres: Double) -> String {
        String(format: "%.2f", metres / Units.metresPerNauticalMile)
    }
    static func date(_ t: Double) -> String {
        Date(timeIntervalSince1970: t).formatted(date: .abbreviated, time: .shortened)
    }
}
