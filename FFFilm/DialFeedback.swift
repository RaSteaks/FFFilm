#if os(iOS)
import AVFoundation
import OSLog
import UIKit

/// The shared detent cue for the frame-rate, media, film-look and duration dials: a soft,
/// short synthesized click with a light haptic, so turning any dial feels like one instrument.
///
/// It stays gentle on purpose:
/// - the click is a low, quickly decaying tone at low volume instead of the system tick;
/// - the ambient audio session follows the Ring/Silent switch and mixes with other audio;
/// - detents closer than `minimumInterval` are skipped, and quick spins play quieter, so a
///   fling sounds like a soft ratchet rather than a buzz;
/// - playback ends with each cue. No continuously running mixer is necessary.
@MainActor
final class DialFeedback {
    static let shared = DialFeedback()

    private let sound = DialSound()
    private let haptic = UIImpactFeedbackGenerator(style: .soft)
    private var lastCue: TimeInterval = 0

    /// Faster detents are dropped rather than queued, which is what keeps a fling soft.
    private let minimumInterval: TimeInterval = 0.035
    /// Detents at least this far apart play at full (still low) level.
    private let restingInterval: TimeInterval = 0.12

    private init() {}

    /// Call when a touch lands on a dial so the first detent plays without start-up latency.
    func prepare() {
        // Tracking may end without crossing a stop. Start audio only when a sound will play.
        haptic.prepare()
    }

    /// One detent. Notches are production-standard stops and land a little firmer and lower.
    func detent(notch: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        let interval = now - lastCue
        guard interval >= minimumInterval else { return }
        lastCue = now
        let pace = min(1, max(0.35, interval / restingInterval))
        haptic.impactOccurred(intensity: (notch ? 0.7 : 0.4) * pace)
        if UserDefaults.standard.object(forKey: "fffilm.dialSound") as? Bool != false {
            Task { [sound] in await sound.play(notch: notch, level: Float(pace), requested: now) }
        }
        haptic.prepare()
    }
}

/// These cues end before the next allowed detent. A pair of short players
/// avoids building a live RemoteIO mixer graph during camera interaction.
/// All session and player calls are serialized off the main actor.
private actor DialSound {
    private var click: AVAudioPlayer?
    private var notchClick: AVAudioPlayer?
    private var retryAfter: TimeInterval = 0

    func play(notch: Bool, level: Float, requested: TimeInterval) {
        // A slow route change must not replay a backlog of stale detents.
        guard requested >= retryAfter, ProcessInfo.processInfo.systemUptime - requested < 0.12 else { return }
        do {
            if click == nil {
                // Ambient already mixes with other apps. The explicit mixing
                // option is intended for playback and recording categories.
                try AVAudioSession.sharedInstance().setCategory(.ambient)
                notchClick = try Self.tone(frequency: 820, duration: 0.020, amplitude: 0.13)
                click = try Self.tone(frequency: 1_150, duration: 0.014, amplitude: 0.09)
            }
            guard ProcessInfo.processInfo.systemUptime - requested < 0.12,
                  let player = notch ? notchClick : click else { return }
            player.volume = level
            player.currentTime = 0
            if player.play() { return }
        } catch {
            Logger(subsystem: "com.rasteaks.FFFilm", category: "DialSound").debug("Dial audio unavailable: \(error.localizedDescription)")
        }
        // Keep haptics available and rebuild the players after an interruption.
        click = nil
        notchClick = nil
        retryAfter = ProcessInfo.processInfo.systemUptime + 2
    }

    /// AVAudioPlayer accepts a self-contained audio file. Wrap the same
    /// soft attack and exponential decay in a tiny in-memory mono PCM WAV.
    private static func tone(frequency: Double, duration: Double, amplitude: Double) throws -> AVAudioPlayer {
        let rate = 44_100
        let frames = Int(Double(rate) * duration)
        let byteCount = UInt32(frames * 2)
        var data = Data(capacity: 44 + Int(byteCount))
        func write<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        write(36 + byteCount)
        data.append(contentsOf: "WAVEfmt ".utf8)
        write(UInt32(16))
        write(UInt16(1)) // Linear PCM
        write(UInt16(1)) // Mono
        write(UInt32(rate))
        write(UInt32(rate * 2))
        write(UInt16(2))
        write(UInt16(16))
        data.append(contentsOf: "data".utf8)
        write(byteCount)
        for frame in 0..<frames {
            let time = Double(frame) / Double(rate)
            let attack = min(1, time / 0.0015)
            let decay = exp(-time / (duration / 5))
            let sample = amplitude * attack * decay * sin(2 * .pi * frequency * time)
            write(Int16((sample * Double(Int16.max)).rounded()))
        }
        return try AVAudioPlayer(data: data, fileTypeHint: AVFileType.wav.rawValue)
    }
}
#endif
