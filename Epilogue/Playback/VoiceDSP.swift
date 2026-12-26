import Foundation

/// Finds the pauses between sentences.
struct SilenceDetector {
    /// Quieter than this counts as silence (about -42 dB).
    var threshold: Float = 0.008
    /// Short pauses belong to the reading and are left alone.
    var minimum: Double = 0.45
    private(set) var isSilent = false
    private var quiet: Double = 0

    /// Takes the loudness of a stretch of sound. Returns the new state when it changes.
    mutating func add(level: Float, seconds: Double) -> Bool? {
        quiet = level < threshold ? quiet + seconds : 0
        let now = quiet >= minimum
        guard now != isSilent else { return nil }
        isSilent = now
        return now
    }
}

/// Makes quiet voices louder without loud passages becoming too loud.
struct VoiceBooster {
    private var envelope: Float = 0
    private var gain: Float = 1
    private var target: Float = 1
    private var counter = 0

    /// The amplification for the next moment, given how loud the sound is right now.
    mutating func next(peak: Float, sampleRate: Float) -> Float {
        // Follows loud sounds quickly and lets go slowly.
        let time: Float = peak > envelope ? 0.005 : 0.25
        envelope += (peak - envelope) / max(1, time * sampleRate)
        counter += 1
        if counter >= 32 {
            counter = 0
            target = Self.gain(for: envelope)
        }
        gain += (target - gain) * 0.01
        return gain
    }

    /// Up to 10 dB for soft speech, nothing for loud speech, and silence isn't turned into noise.
    static func gain(for level: Float) -> Float {
        guard level > 0.004 else { return 1 }
        let db = 20 * log10(level)
        let boost = min(10, max(0, (-6 - db) * 0.6))
        return pow(10, boost / 20)
    }

    /// Rounds off peaks instead of cutting them.
    static func limit(_ x: Float) -> Float {
        let size = abs(x)
        guard size > 0.8 else { return x }
        return (x < 0 ? -1 : 1) * (0.8 + 0.2 * tanh((size - 0.8) / 0.2))
    }
}
