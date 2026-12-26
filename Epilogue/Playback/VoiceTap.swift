import AVFoundation
import MediaToolbox
import os

/// Voice boost and silence detection inside the audiobook player's sound. Only attached when one of them is on.
enum VoiceTap {
    static let boostKey = "player.voiceBoost"
    static let silenceKey = "player.skipSilence"
    static var boost: Bool { UserDefaults.standard.bool(forKey: boostKey) }
    static var skipsSilence: Bool { UserDefaults.standard.bool(forKey: silenceKey) }

    static func attach(to item: AVPlayerItem, onSilence: @escaping (Bool) -> Void) async {
        guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first,
              let tap = make(VoiceTapContext(boost: boost, detects: skipsSilence, onSilence: onSilence)) else { return }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        item.audioMix = mix
    }

    private static func make(_ context: VoiceTapContext) -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(context).toOpaque(),
            init: { _, info, storage in storage.pointee = info },
            finalize: { tap in
                Unmanaged<VoiceTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let context = Unmanaged<VoiceTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let asbd = format.pointee
                context.sampleRate = asbd.mSampleRate
                context.supported = asbd.mFormatID == kAudioFormatLinearPCM && asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
                    && asbd.mBitsPerChannel == 32 && asbd.mSampleRate > 0
            },
            unprepare: { _ in },
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else { return }
                let context = Unmanaged<VoiceTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                context.process(buffers, frames: Int(framesOut.pointee))
            }
        )
        var tap: MTAudioProcessingTap?
        // Before the speed change, so pauses are measured in book time.
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        return status == noErr ? tap : nil
    }
}

private final class VoiceTapContext {
    var sampleRate: Double = 44100
    var supported = false
    private let boost: Bool
    private let detects: Bool
    private let onSilence: (Bool) -> Void
    private var detector = SilenceDetector()
    private var booster = VoiceBooster()

    init(boost: Bool, detects: Bool, onSilence: @escaping (Bool) -> Void) {
        self.boost = boost
        self.detects = detects
        self.onSilence = onSilence
    }

    func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard supported, frames > 0 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        var total: Float = 0
        var samples = 0
        for frame in 0..<frames {
            var peak: Float = 0
            for buffer in buffers {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let channels = Int(buffer.mNumberChannels)
                guard (frame + 1) * channels * MemoryLayout<Float>.size <= Int(buffer.mDataByteSize) else { continue }
                for channel in 0..<channels {
                    let value = data[frame * channels + channel]
                    peak = max(peak, abs(value))
                    total += value * value
                    samples += 1
                }
            }
            guard boost else { continue }
            let gain = booster.next(peak: peak, sampleRate: Float(sampleRate))
            for buffer in buffers {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let channels = Int(buffer.mNumberChannels)
                guard (frame + 1) * channels * MemoryLayout<Float>.size <= Int(buffer.mDataByteSize) else { continue }
                for channel in 0..<channels {
                    data[frame * channels + channel] = VoiceBooster.limit(data[frame * channels + channel] * gain)
                }
            }
        }
        guard detects, samples > 0 else { return }
        let level = (total / Float(samples)).squareRoot()
        if let silent = detector.add(level: level, seconds: Double(frames) / sampleRate) {
            let report = onSilence
            DispatchQueue.main.async { report(silent) }
        }
    }
}
