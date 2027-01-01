import AVFoundation
import MediaToolbox
import Observation
import os

/// What an equalizer setting applies to. A song's own beats its album's, which beats the general one.
enum EQScope: String, CaseIterable, Identifiable {
    case song, album, all
    var id: String { rawValue }
    var title: String {
        switch self {
        case .song: return "This song"
        case .album: return "This album"
        case .all: return "All music"
        }
    }
}

/// Graphic equalizer settings (10 bands, ±12 dB): a general one, and others for single songs and albums.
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
    private(set) var general: [Float]
    /// Saved settings of single songs and albums.
    private(set) var overrides: [String: [Float]]
    /// The song that's playing and its album, as `overrides` knows them.
    private(set) var songKey: String?
    private(set) var albumKey: String?

    @ObservationIgnored private let defaults: UserDefaults
    /// Set by the player: puts the equalizer into songs that are already open.
    @ObservationIgnored var onNeedsTap: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: "music.eq.enabled")
        let saved = defaults.array(forKey: "music.eq.gains") as? [Double]
        general = saved?.count == 10 ? saved!.map { Float($0) } : [Float](repeating: 0, count: 10)
        let own = defaults.dictionary(forKey: "music.eq.overrides") as? [String: [Double]] ?? [:]
        overrides = own.filter { $0.value.count == 10 }.mapValues { $0.map { Float($0) } }
        push()
    }

    /// What plays right now.
    var gains: [Float] { gains(for: .song) }

    /// The setting in force for this scope: its own, or the next more general one.
    func gains(for scope: EQScope) -> [Float] {
        if scope == .song, let key = songKey, let own = overrides[key] { return own }
        if scope != .all, let key = albumKey, let own = overrides[key] { return own }
        return general
    }

    func hasOwn(_ scope: EQScope) -> Bool {
        key(scope).map { overrides[$0] != nil } ?? false
    }

    /// The scope whose setting is the one being heard.
    var heardScope: EQScope { hasOwn(.song) ? .song : hasOwn(.album) ? .album : .all }

    private func key(_ scope: EQScope) -> String? {
        switch scope {
        case .song: return songKey
        case .album: return albumKey
        case .all: return nil
        }
    }

    /// Another song started: its settings, or its album's, take over.
    func playing(song: String?, album: String?) {
        let newSong = song.map { "song:" + $0 }
        let newAlbum = album.map { "album:" + $0 }
        guard newSong != songKey || newAlbum != albumKey else { return }
        songKey = newSong
        albumKey = newAlbum
        EQMeter.shared.stop()
        push()
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: "music.eq.enabled")
        push()
        if value { onNeedsTap?() }
    }

    /// Starts measuring the song that's playing, for a suggestion from its sound.
    func listen() {
        EQMeter.shared.start()
        onNeedsTap?()
    }

    func setGain(_ band: Int, _ value: Float, scope: EQScope = .all) {
        var changed = gains(for: scope)
        guard changed.indices.contains(band) else { return }
        changed[band] = value
        apply(changed, scope: scope)
    }

    func apply(_ preset: [Float], scope: EQScope = .all) {
        guard preset.count == 10 else { return }
        if scope == .all {
            general = preset
            defaults.set(general.map { Double($0) }, forKey: "music.eq.gains")
        } else if let key = key(scope) {
            overrides[key] = preset
            saveOverrides()
        }
        push()
    }

    /// Back to the more general setting.
    func removeOwn(_ scope: EQScope) {
        guard let key = key(scope) else { return }
        overrides[key] = nil
        saveOverrides()
        push()
    }

    private func saveOverrides() {
        defaults.set(overrides.mapValues { $0.map { Double($0) } }, forKey: "music.eq.overrides")
    }

    private func push() {
        // Switched off, every band is at zero, which leaves the sound untouched.
        EQParams.shared.set(enabled ? gains : [Float](repeating: 0, count: 10))
    }
}

/// Measures how much of each band a song has, for a suggestion made from its sound.
final class EQMeter: @unchecked Sendable {
    static let shared = EQMeter()
    /// Seconds of music that are listened to.
    static let seconds = 10.0

    private struct State {
        var listening = false
        var energy = [Double](repeating: 0, count: 10)
        var frames = 0.0
        var needed = 0.0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func start() {
        state.withLock { $0 = State(listening: true) }
    }

    func stop() { state.withLock { $0.listening = false } }

    var isListening: Bool { state.withLock { $0.listening } }

    /// How much has been heard, from 0 to 1.
    var progress: Double { state.withLock { $0.needed > 0 ? min(1, $0.frames / $0.needed) : 0 } }

    /// The energy per band once enough has been heard.
    var result: [Double]? {
        state.withLock { heard -> [Double]? in
            guard heard.needed > 0, heard.frames >= heard.needed else { return nil }
            let frames = heard.frames
            return heard.energy.map { $0 / frames }
        }
    }

    func add(_ energy: [Double], frames: Int, sampleRate: Double) {
        state.withLock {
            guard $0.listening else { return }
            for band in 0..<10 { $0.energy[band] += energy[band] }
            $0.frames += Double(frames)
            $0.needed = sampleRate * Self.seconds
            if $0.frames >= $0.needed { $0.listening = false }
        }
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
    private var meterStates = [BiquadState](repeating: BiquadState(), count: 10)
    /// Turned down a little while a band is boosted, to leave room for it.
    private var preamp: Float = 1
    private var boosting = false

    /// Half of the biggest boost, in decibels, taken off the whole signal.
    static func preamp(for gains: [Float]) -> Float { powf(10, -max(0, gains.max() ?? 0) / 40) }

    /// Unchanged up to nine tenths of full volume, then bent so it never goes past it.
    static func limited(_ x: Float) -> Float {
        let size = abs(x)
        guard size > 0.9 else { return x }
        return (x < 0 ? -1 : 1) * (0.9 + 0.1 * tanhf((size - 0.9) / 0.1))
    }

    private func updateFilters(_ gains: [Float]) {
        let boost = max(0, gains.max() ?? 0)
        boosting = boost > 0.05
        preamp = Self.preamp(for: gains)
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

    /// One band-pass filter per band over the first channel; its energy is what the song has there.
    private func measure(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int) {
        guard let buffer = buffers.first, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
        let channels = max(1, Int(buffer.mNumberChannels))
        let count = min(frames, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / channels)
        var energy = [Double](repeating: 0, count: 10)
        for band in 0..<10 where Double(EQParams.frequencies[band]) < sampleRate * 0.45 {
            let w0 = 2 * Double.pi * Double(EQParams.frequencies[band]) / sampleRate
            let alpha = sin(w0) / (2 * 1.41)
            let a0 = 1 + alpha
            let b0 = Float(alpha / a0), a1 = Float(-2 * cos(w0) / a0), a2 = Float((1 - alpha) / a0)
            var s = meterStates[band]
            var sum: Float = 0
            for i in 0..<count {
                let x = data[i * channels]
                let y = b0 * x - b0 * s.x2 - a1 * s.y1 - a2 * s.y2
                s.x2 = s.x1; s.x1 = x; s.y2 = s.y1; s.y1 = y
                sum += y * y
            }
            meterStates[band] = s
            energy[band] = Double(sum)
        }
        EQMeter.shared.add(energy, frames: count, sampleRate: sampleRate)
    }

    func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard supported, frames > 0 else { return }
        if let update = EQParams.shared.changed(since: version) {
            version = update.version
            updateFilters(update.gains)
        }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        // Before the equalizer, so its setting doesn't colour what is measured.
        if EQMeter.shared.isListening { measure(buffers, frames: frames) }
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
                guard boosting else { continue }
                // Peaks that would still go over full volume are rounded off instead of clipped.
                for i in 0..<count {
                    let index = i * channels + channel
                    data[index] = Self.limited(data[index] * preamp)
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
