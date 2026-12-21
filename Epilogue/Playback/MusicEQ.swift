import AVFoundation
import MediaToolbox
import Observation
import os

/// Graphic equalizer settings (10 bands, ±12 dB).
@MainActor @Observable
final class EQSettings {
    static let shared = EQSettings()
    static let presets: [(name: String, gains: [Float])] = [
        ("Flat", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        ("Bass Boost", [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        ("Treble Boost", [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]),
        ("Vocal", [-2, -2, -1, 1, 3, 3, 2, 1, 0, -1]),
        ("Rock", [4, 3, 1, -1, -2, -1, 2, 3, 4, 4]),
        ("Classical", [3, 2, 1, 0, 0, 0, -1, -1, 2, 3]),
        ("Late Night", [3, 2, 0, -1, -1, 0, 1, 2, 3, 2]),
    ]

    private(set) var enabled: Bool
    private(set) var gains: [Float]

    private init() {
        enabled = UserDefaults.standard.bool(forKey: "music.eq.enabled")
        let saved = UserDefaults.standard.array(forKey: "music.eq.gains") as? [Double]
        gains = saved?.count == 10 ? saved!.map { Float($0) } : [Float](repeating: 0, count: 10)
        EQParams.shared.set(gains)
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: "music.eq.enabled")
    }

    func setGain(_ band: Int, _ value: Float) {
        guard gains.indices.contains(band) else { return }
        gains[band] = value
        push()
    }

    func apply(_ preset: [Float]) {
        gains = preset
        push()
    }

    private func push() {
        UserDefaults.standard.set(gains.map { Double($0) }, forKey: "music.eq.gains")
        EQParams.shared.set(gains)
    }
}

/// Shared with the audio thread, so every access goes through a lock.
final class EQParams: @unchecked Sendable {
    static let shared = EQParams()
    static let frequencies: [Float] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    private struct State {
        var gains = [Float](repeating: 0, count: 10)
        var version = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func set(_ gains: [Float]) {
        state.withLock {
            $0.gains = gains
            $0.version += 1
        }
    }

    /// The gains, or nil when nothing changed since `version`.
    func changed(since version: Int) -> (gains: [Float], version: Int)? {
        state.withLock { $0.version == version ? nil : (gains: $0.gains, version: $0.version) }
    }
}

private struct Biquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
}

private struct BiquadState {
    var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0
}

/// Runs the equalizer inside AVPlayer's audio pipeline (an audio processing tap).
final class EQTapContext {
    var sampleRate: Double = 44100
    var supported = false
    var nonInterleaved = true
    var version = -1
    private var filters = [Biquad](repeating: Biquad(), count: 10)
    private var states: [[BiquadState]] = Array(repeating: [BiquadState](repeating: BiquadState(), count: 10), count: 8)

    private func updateFilters(_ gains: [Float]) {
        for band in 0..<10 {
            let gain = gains[band]
            // A band close to the file's upper frequency limit can't be filtered cleanly (it would turn into noise).
            if abs(gain) < 0.05 || Double(EQParams.frequencies[band]) > sampleRate * 0.45 { filters[band] = Biquad(); continue }
            let a = pow(10, Double(gain) / 40)
            let w0 = 2 * Double.pi * Double(EQParams.frequencies[band]) / sampleRate
            let alpha = sin(w0) / (2 * 1.2)
            let cosw = cos(w0)
            let a0 = 1 + alpha / a
            filters[band] = Biquad(
                b0: Float((1 + alpha * a) / a0), b1: Float(-2 * cosw / a0), b2: Float((1 - alpha * a) / a0),
                a1: Float(-2 * cosw / a0), a2: Float((1 - alpha / a) / a0)
            )
        }
    }

    func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard supported, frames > 0 else { return }
        if let update = EQParams.shared.changed(since: version) {
            version = update.version
            updateFilters(update.gains)
        }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        for (bufferIndex, buffer) in buffers.enumerated() {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let channels = max(1, Int(buffer.mNumberChannels))
            let available = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / channels
            let count = min(frames, available)
            for channel in 0..<channels {
                let stateIndex = min(7, nonInterleaved ? bufferIndex : channel)
                for band in 0..<10 {
                    let f = filters[band]
                    if f.b0 == 1 && f.b1 == 0 && f.b2 == 0 && f.a1 == 0 && f.a2 == 0 { continue }
                    var s = states[stateIndex][band]
                    for i in 0..<count {
                        let index = i * channels + channel
                        let x = data[index]
                        let y = f.b0 * x + f.b1 * s.x1 + f.b2 * s.x2 - f.a1 * s.y1 - f.a2 * s.y2
                        s.x2 = s.x1; s.x1 = x; s.y2 = s.y1; s.y1 = y
                        data[index] = y
                    }
                    states[stateIndex][band] = s
                }
            }
        }
    }
}

enum EQTap {
    /// Attaches the equalizer to a player item once its audio track is available.
    static func attach(to item: AVPlayerItem) async {
        guard let tracks = try? await item.asset.loadTracks(withMediaType: .audio), let track = tracks.first,
              let tap = makeTap() else { return }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        item.audioMix = mix
    }

    private static func makeTap() -> MTAudioProcessingTap? {
        let context = EQTapContext()
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(context).toOpaque(),
            init: { _, clientInfo, storage in
                storage.pointee = clientInfo
            },
            finalize: { tap in
                Unmanaged<EQTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let context = Unmanaged<EQTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let asbd = format.pointee
                context.sampleRate = asbd.mSampleRate
                let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
                context.nonInterleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
                context.supported = asbd.mFormatID == kAudioFormatLinearPCM && isFloat && asbd.mBitsPerChannel == 32
                context.version = -1
            },
            unprepare: { _ in },
            process: { tap, frames, _, bufferList, framesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut)
                guard status == noErr else { return }
                let context = Unmanaged<EQTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                context.process(bufferList, frames: Int(framesOut.pointee))
            }
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr else { return nil }
        return tap
    }
}
