import NaKojaCore
import SwiftUI

/// Choices kept between launches.
enum Setting {
    static let night = "night"
    static let page = "page"
    static let magnetic = "magnetic"
    static let magneticDefault = true
}

/// Three stacked boxes: heading, speed, heel. Used for both live sailing and replay.
struct Instruments: View {
    let state: InstrumentState
    let now: Double
    @AppStorage(Setting.magnetic) private var magnetic = Setting.magneticDefault

    var body: some View {
        GeometryReader { geo in
            let gap = 8.0
            let height = geo.size.height - 2 * gap
            VStack(spacing: gap) {
                heading.frame(height: height * 0.41)
                speed.frame(height: height * 0.41)
                HeelBox(heel: state.heel(at: now), isZeroed: state.calibration.level != nil)
                    .frame(height: height * 0.18)
            }
        }
    }

    private var heading: some View {
        let north = magnetic ? "M" : "T"
        let value = magnetic ? state.headingMagnetic(at: now) : state.headingTrue(at: now)
        let cog = magnetic ? state.cogMagnetic(at: now) : state.cog(at: now)
        return Box(title: "HEADING", corner: "°\(north)") {
            BigNumber(value.map(Format.bearing) ?? "---")
            Text("COG \(cog.map { Format.bearing($0) + "°" } ?? "---")")
                .font(.system(size: 30, weight: .semibold)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var speed: some View {
        let knots = state.sogKnots(at: now)
        return Box(title: "SOG", corner: "kn") {
            BigNumber(knots.map { String(format: "%.1f", $0) } ?? "-.-")
            TrendBar(trend: state.sogTrendKnots(at: now))
            HStack {
                Text("TRIP \(Format.nauticalMiles(state.distance)) NM")
                Spacer()
                Text(String(format: "MAX %.1f", state.maxSog * Units.knotsPerMps))
            }
            .font(.system(size: 20, weight: .semibold)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

struct Box<Content: View>: View {
    let title: String
    let corner: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(corner)
            }
            .font(.system(size: 20, weight: .semibold))
            content
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary, lineWidth: 2))
    }
}

/// Fills whatever space the box has left.
struct BigNumber: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        GeometryReader { geo in
            Text(text)
                .font(.system(size: min(geo.size.height * 1.12, geo.size.width * 0.52), weight: .bold))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.4)
                .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

/// Speed now against its ten-second average, a tenth of a knot per segment:
/// blue to the right when gaining, orange to the left when losing.
private struct TrendBar: View {
    let trend: Double?
    private static let each = 10

    var body: some View {
        let tenths = Int(((trend ?? 0) * 10).rounded())
        VStack(spacing: 2) {
            HStack(spacing: 3) {
                ForEach(0..<Self.each, id: \.self) { i in
                    segment(-tenths >= Self.each - i, .orange)
                }
                Rectangle().frame(width: 3, height: 32)
                ForEach(0..<Self.each, id: \.self) { i in
                    segment(tenths > i, .blue)
                }
            }
            .frame(height: 32)
            HStack {
                Text("−1 kn").frame(maxWidth: .infinity, alignment: .leading)
                Text(trend == nil ? "--" : tenths == 0 ? "STEADY" : tenths > 0 ? "GAINING" : "LOSING")
                Text("+1 kn").frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.system(size: 14, weight: .semibold))
        }
        .accessibilityHidden(true)
    }

    private func segment(_ on: Bool, _ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(on ? color : Color.primary.opacity(0.15)).frame(height: 24)
    }
}

/// A level line with a marker that slides towards the low side.
private struct HeelBox: View {
    let heel: Double?
    let isZeroed: Bool
    private static let range = 40.0

    var body: some View {
        Box(title: "HEEL", corner: isZeroed ? reading : "NOT ZEROED  \(reading)") {
            GeometryReader { geo in
                let middle = geo.size.width / 2
                let scale = (middle - 12) / Self.range
                let line = geo.size.height * 0.42
                ForEach(Array(stride(from: -Self.range, through: Self.range, by: 10)), id: \.self) { mark in
                    Rectangle().frame(width: 2, height: mark == 0 ? 28 : 14)
                        .position(x: middle + mark * scale, y: line)
                    Text("\(Int(abs(mark)))").font(.system(size: 14, weight: .semibold))
                        .position(x: middle + mark * scale, y: line + 24)
                }
                Rectangle().frame(height: 3).position(x: middle, y: line)
                if let heel {
                    let x = min(Self.range, max(-Self.range, heel)) * scale
                    Rectangle().fill(side).frame(width: abs(x), height: 10)
                        .position(x: middle + x / 2, y: line)
                    Circle().fill(side).stroke(.background, lineWidth: 2).frame(width: 26, height: 26)
                        .position(x: middle + x, y: line)
                }
            }
            .animation(.linear(duration: 0.25), value: heel)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Heel \(reading)")
    }

    /// Navigation-light colours: red to port, green to starboard.
    private var side: Color { (heel ?? 0) < 0 ? .red : .green }

    private var reading: String {
        guard let heel else { return "--" }
        let degrees = Int(abs(heel).rounded())
        return degrees == 0 ? "0°" : "\(degrees)° \(heel < 0 ? "PORT" : "STBD")"
    }
}

/// Says when a sensor can't be trusted.
struct SensorStatus: View {
    let state: InstrumentState
    let now: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch state.gpsStatus(at: now) {
            case .none: light("No GPS yet", .orange)
            case .stale: light("GPS LOST", .red)
            case .poor: light("GPS weak ±\(accuracy) m", .orange)
            case .good: light("GPS ±\(accuracy) m", .green)
            }
            if !state.isMotionLive(at: now) {
                light("No motion sensor", .orange)
            } else if state.isMotionFaulty {
                light(state.headingMagnetic(at: now) == nil ? "COMPASS FAULT" : "Sensor drift, corrected", .orange)
            } else if let heading = state.heading, heading.acc > 20 {
                light("Compass ±\(Int(heading.acc))°", .orange)
            }
        }
        .font(.system(size: 15, weight: .semibold))
    }

    private var accuracy: Int { Int((state.fix?.hAcc ?? 0).rounded()) }

    private func light(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 10, height: 10)
            Text(text)
        }
    }
}

enum Format {
    static func bearing(_ degrees: Double) -> String {
        String(format: "%03d", Int(degrees.rounded()) % 360)
    }
    static func duration(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }
    /// 4:59 before the gun. Rounds up, so 0:00 shows only once it has gone.
    static func countdown(_ seconds: Double) -> String {
        let s = seconds > 0 ? Int(seconds.rounded(.up)) : Int(-seconds)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
    static func nauticalMiles(_ metres: Double) -> String {
        String(format: "%.2f", metres / Units.metresPerNauticalMile)
    }
    static func date(_ t: Double) -> String {
        Date(timeIntervalSince1970: t).formatted(date: .abbreviated, time: .shortened)
    }
}
