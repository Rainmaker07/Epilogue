import AVFoundation
import Foundation

// Used by both the audiobook and the music player.

/// Tells a player about phone calls, alarms and unplugged headphones.
@MainActor
final class AudioSessionEvents {
    var onInterrupted: (() -> Void)?
    /// The interruption is over; true when the system says playback may continue.
    var onInterruptionEnded: ((Bool) -> Void)?
    var onHeadphonesRemoved: (() -> Void)?

    init() {
        let center = NotificationCenter.default
        _ = center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init(rawValue:))
            let mayResume = options?.contains(.shouldResume) == true
            MainActor.assumeIsolated {
                switch type {
                case .began?: self?.onInterrupted?()
                case .ended?: self?.onInterruptionEnded?(mayResume)
                default: break
                }
            }
        }
        _ = center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            guard reason == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated { self?.onHeadphonesRemoved?() }
        }
    }
}

/// While a seek is under way the player still reports the old time (or 0), so its clock isn't to be trusted.
struct SeekState {
    private(set) var isPending = false
    private var token = 0
    private var started = Date.distantPast

    mutating func begin() -> Int {
        token += 1
        isPending = true
        started = Date()
        return token
    }

    mutating func end(_ finished: Int) { if finished == token { isPending = false } }
    mutating func reset() { isPending = false }

    /// Whether the player's time can be used. It arrived, or, as a safety net, the seek never reported back.
    mutating func isSettled(playerTime: TimeInterval, target: TimeInterval, isPlaying: Bool) -> Bool {
        if isPending, isPlaying, abs(playerTime - target) < 3 || Date().timeIntervalSince(started) > 5 { isPending = false }
        return !isPending
    }
}

enum StreamWatchdog {
    /// Waits 15 seconds and explains what is wrong if the player still isn't playing.
    @MainActor
    static func watch(_ player: AVPlayer, item: AVPlayerItem, url: URL, isWanted: () -> Bool) async -> String? {
        try? await Task.sleep(for: .seconds(15))
        guard !Task.isCancelled, isWanted(), player.timeControlStatus != .playing, item.status != .failed else { return nil }
        let reason = player.reasonForWaitingToPlay?.rawValue ?? "none"
        let check = await PlexHTTP.probe(url)
        guard !Task.isCancelled, isWanted(), player.timeControlStatus != .playing else { return nil }
        let relay = PlexRelay.isRelay(url) ? PlexRelay.notice + "\n\n" : ""
        return relay + "Still not playing after 15 seconds. Server check: \(check). Player status: \(item.status.rawValue), waiting reason: \(reason)."
    }
}

/// Chapter lists read from files, kept so a book page fills in at once and nothing is read twice.
enum ChapterCache {
    private struct Saved: Codable { var title: String; var start: TimeInterval; var end: TimeInterval }

    private static let folder: URL = {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Epilogue/Chapters", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private static func file(_ key: String) -> URL {
        folder.appendingPathComponent(String(key.map { $0.isLetter || $0.isNumber ? $0 : "-" }.suffix(180)) + ".json")
    }

    static func load(_ key: String) -> [Chapter]? {
        guard let data = try? Data(contentsOf: file(key)), let saved = try? JSONDecoder().decode([Saved].self, from: data) else { return nil }
        return saved.enumerated().map { Chapter(id: $0.offset, title: $0.element.title, start: $0.element.start, end: $0.element.end) }
    }

    static func save(_ chapters: [Chapter], _ key: String) {
        let saved = chapters.map { Saved(title: $0.title, start: $0.start, end: $0.end) }
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: file(key), options: .atomic)
    }

    static func remove(_ key: String) { try? FileManager.default.removeItem(at: file(key)) }
}
