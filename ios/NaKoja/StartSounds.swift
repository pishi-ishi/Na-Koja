import AVFoundation
import NaKojaCore
import UIKit

/// Countdown beeps and alarms. Plays even with the ring switch on silent, over any music.
@MainActor
final class StartSounds {
    private var players: [Sound: AVAudioPlayer] = [:]

    enum Sound: CaseIterable {
        case tick, minute, gun, ocs, close, clear, crossed

        /// Pitch in hertz (0 is silence) and length in seconds of each note.
        fileprivate var notes: [(Double, Double)] {
            switch self {
            case .tick: [(1200, 0.08)]
            case .minute: [(1000, 0.5)]
            case .gun: [(1500, 1.2)]
            case .ocs: Array(repeating: [(900, 0.25), (600, 0.25)], count: 5).flatMap { $0 }
            case .close: [(700, 0.3), (0, 0.15), (700, 0.3)]
            case .crossed: [(1000, 0.2), (0, 0.1), (1000, 0.2)]
            case .clear: [(900, 0.15), (1200, 0.15), (1600, 0.3)]
            }
        }
    }

    func play(_ cue: StartCue) {
        switch cue {
        case .tick: sound(.tick)
        case .minute: sound(.minute)
        case .gun: sound(.gun)
        }
    }

    func play(_ result: StartResult) {
        switch result {
        case .ocs: sound(.ocs); UINotificationFeedbackGenerator().notificationOccurred(.error)
        case .close: sound(.close); UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .returned: sound(.clear); UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .clear: break
        }
    }

    /// The line was crossed with no countdown running.
    func playCrossing() { sound(.crossed); UINotificationFeedbackGenerator().notificationOccurred(.warning) }

    private func sound(_ name: Sound) {
        if players.isEmpty {
            try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
            for s in Sound.allCases {
                players[s] = try? AVAudioPlayer(data: Self.wav(s.notes))
                players[s]?.prepareToPlay()
            }
        }
        players[name]?.currentTime = 0
        players[name]?.play()
    }

    /// A mono 16-bit WAV file.
    private static func wav(_ notes: [(Double, Double)]) -> Data {
        let rate = 22_050.0
        var samples: [Int16] = []
        for (pitch, length) in notes {
            let count = Int(length * rate)
            for i in 0..<count {
                // Short fades stop clicks at the ends.
                let fade = min(1, Double(min(i, count - i)) / 100)
                samples.append(Int16(sin(2 * .pi * pitch * Double(i) / rate) * 30_000 * fade))
            }
        }
        var d = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        d.append(contentsOf: "RIFF".utf8); put(36 + bytes); d.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        d.append(contentsOf: "data".utf8); put(bytes)
        samples.forEach { put($0) }
        return d
    }
}
