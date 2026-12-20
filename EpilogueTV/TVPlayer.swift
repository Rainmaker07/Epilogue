import AVFoundation
import MediaPlayer
import Observation
import SwiftUI
import UIKit

/// One song or one part of an audiobook, ready to stream.
struct TVPlayItem: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let thumb: String?
    let duration: TimeInterval
    let url: URL
    let mimeType: String?
    var lyricsKey: String? = nil
    var rating: Double? = nil
    var gain: Double? = nil
    var isBook = false
}

enum TVSleepOption: Hashable {
    case minutes(Int), endOfChapter
    var label: String {
        switch self {
        case .minutes(let m): return "\(m) minutes"
        case .endOfChapter: return "End of chapter / track"
        }
    }
}

/// Streams audiobooks and music, reports progress back to Plex, and drives the Siri Remote controls.
@MainActor @Observable
final class TVPlayer {
    private(set) var items: [TVPlayItem] = []
    private(set) var index = 0
    private(set) var position: TimeInterval = 0
    private(set) var isPlaying = false
    private(set) var artwork: UIImage?
    private(set) var tint: Color = TVTheme.defaultTint
    private(set) var chapters: [Chapter] = []
    var showsNowPlaying = false
    private(set) var shuffle = false
    private(set) var repeatMode: RepeatMode = .off
    private(set) var rate: Float = 1
    private(set) var lyrics: Lyrics?
    private(set) var ratings: [String: Double] = [:]
    private(set) var sleepDeadline: Date?
    private(set) var sleepAtEnd = false
    @ObservationIgnored private var originalItems: [TVPlayItem] = []
    static let speeds: [Float] = [0.75, 1, 1.25, 1.5, 1.75, 2]
    static var levelingEnabled: Bool { UserDefaults.standard.object(forKey: "tv.leveling") as? Bool ?? true }

    @ObservationIgnored private var player = AVPlayer()
    @ObservationIgnored private var idle = AVPlayer()
    @ObservationIgnored private var fadeTimer: Timer?
    @ObservationIgnored private var fadeOutgoing: AVPlayer?
    @ObservationIgnored private var fadeStart = Date()
    @ObservationIgnored private var fadeLength: Double = 1
    @ObservationIgnored private var fadeTarget: Float = 1
    @ObservationIgnored private var fadeStartVolume: Float = 1
    static var crossfadeSeconds: Double { UserDefaults.standard.double(forKey: "tv.crossfade") }
    @ObservationIgnored private var server: PlexServer?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastReport = Date.distantPast
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var sessionReady = false

    var current: TVPlayItem? { items.indices.contains(index) ? items[index] : nil }
    var duration: TimeInterval { current?.duration ?? 0 }

    var currentChapterIndex: Int? {
        guard chapters.count > 1 else { return nil }
        return chapters.lastIndex { $0.start <= position + 0.25 } ?? 0
    }
    var currentChapter: Chapter? { currentChapterIndex.map { chapters[$0] } }

    /// Chapters of a single-file audiobook: marks inside the file first, then Plex's list.
    static func loadChapters(for item: TVPlayItem, server: PlexServer) async -> [Chapter] {
        var found = await MP4Chapters.read(url: item.url)
        if found.count < 2, let meta = try? await server.cachedList(
            "/library/metadata/\(item.id)", [("includeChapters", "1")], suffix: "chapters-\(item.id)"
        ).first {
            found = []
            for (index, chapter) in meta.chapters.enumerated() {
                guard let start = chapter.startTimeOffset, let end = chapter.endTimeOffset, end > start else { continue }
                found.append(Chapter(id: index, title: chapter.tag?.nonEmpty ?? "Chapter \(index + 1)",
                                     start: TimeInterval(start) / 1000, end: TimeInterval(end) / 1000))
            }
        }
        return found.count > 1 ? found : []
    }

    init() {
        configureRemoteCommands()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    static func item(for track: PlexMetadata, server: PlexServer, title: String? = nil, subtitle: String, thumb: String?, isBook: Bool = false) -> TVPlayItem? {
        guard let part = track.part else { return nil }
        let audio = part.streams.first { $0.streamType == 2 }
        var item = TVPlayItem(
            id: track.ratingKey, title: title ?? track.title, subtitle: subtitle, thumb: thumb,
            duration: track.seconds, url: server.streamURL(partKey: part.key),
            mimeType: mime(container: part.container, file: part.file)
        )
        item.lyricsKey = part.streams.first { $0.streamType == 4 }?.key
        item.rating = track.userRating
        item.gain = audio?.gain ?? audio?.albumGain
        item.isBook = isBook
        return item
    }

    /// A song straight from Plex metadata (search results, song lists, playlists).
    static func songItem(_ track: PlexMetadata, server: PlexServer) -> TVPlayItem? {
        item(for: track, server: server, subtitle: track.originalTitle?.nonEmpty ?? track.grandparentTitle ?? "",
             thumb: track.parentThumb ?? track.thumb ?? track.grandparentThumb)
    }

    private static func mime(container: String?, file: String?) -> String? {
        let ext = (container ?? file.map { URL(fileURLWithPath: $0).pathExtension } ?? "").lowercased()
        switch ext {
        case "m4b", "m4a", "mp4", "alac": return "audio/mp4"
        case "mp3", "mpeg": return "audio/mpeg"
        case "aac": return "audio/aac"
        case "flac": return "audio/flac"
        default: return nil
        }
    }

    // MARK: Starting

    func start(_ items: [TVPlayItem], at index: Int, offset: TimeInterval = 0, server: PlexServer) {
        guard items.indices.contains(index) else { return }
        self.server = server
        self.items = items
        originalItems = items
        shuffle = false
        load(index, offset: offset)
        showsNowPlaying = true
    }

    func stop() {
        report("stopped")
        finishFade()
        idle.pause()
        player.pause()
        player.replaceCurrentItem(with: nil)
        items = []
        isPlaying = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func prepareSession() {
        guard !sessionReady else { return }
        sessionReady = true
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    private func load(_ newIndex: Int, offset: TimeInterval, fade: Double = 0) {
        if current != nil { report("stopped") }
        prepareSession()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        index = newIndex
        let item = items[newIndex]
        let playerItem = AVPlayerItem(asset: PlexStreamLoader.makeAsset(url: item.url, mime: item.mimeType))
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.itemEnded() }
        }
        var outgoing: AVPlayer?
        if fade > 0, player.currentItem != nil {
            finishFade()
            outgoing = player
            swap(&player, &idle)        // the other player becomes the active one
        } else {
            finishFade()
        }
        player.replaceCurrentItem(with: playerItem)
        if !item.isBook, EQSettings.shared.enabled { Task { await EQTap.attach(to: playerItem) } }
        position = offset
        if offset > 1 {
            player.seek(to: CMTime(seconds: offset, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        let targetVolume: Float = item.isBook || !Self.levelingEnabled ? 1 : Float(min(1, pow(10, (item.gain ?? 0) / 20)))
        player.volume = outgoing == nil ? targetVolume : 0
        player.defaultRate = rate
        player.play()
        player.rate = rate
        if let outgoing { startFade(outgoing: outgoing, target: targetVolume, length: fade) }
        isPlaying = true
        loadArtwork(item)
        loadLyrics(item)
        chapters = []
        if items.count == 1, item.mimeType == "audio/mp4", let server {
            Task { [weak self] in
                let found = await Self.loadChapters(for: item, server: server)
                guard let self, self.current?.id == item.id else { return }
                self.chapters = found
                self.updateNowPlaying()
            }
        }
        updateNowPlaying()
        report("playing")
    }

    private func itemEnded() {
        if let server, let finished = current {
            Task { try? await server.scrobble(finished.id) }
        }
        if repeatMode == .one {
            load(index, offset: 0)
        } else if index + 1 < items.count {
            load(index + 1, offset: 0)
        } else if repeatMode == .all, !items.isEmpty {
            load(0, offset: 0)
        } else {
            report("stopped")
            isPlaying = false
            updateNowPlaying()
        }
    }

    // MARK: Transport

    func play() {
        guard current != nil else { return }
        player.play()
        player.rate = rate
        isPlaying = true
        updateNowPlaying()
        report("playing")
    }

    func pause() {
        finishFade()
        idle.pause()
        player.pause()
        isPlaying = false
        updateNowPlaying()
        report("paused")
    }

    func togglePlayPause() { isPlaying ? pause() : play() }

    func skip(by seconds: TimeInterval) { seek(to: position + seconds) }

    func seek(to time: TimeInterval) {
        finishFade()
        let target = min(max(0, time), max(0, duration - 0.5))
        position = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        updateNowPlaying()
        report(isPlaying ? "playing" : "paused")
    }

    func next() {
        if let chapter = currentChapterIndex, chapter + 1 < chapters.count { seek(to: chapters[chapter + 1].start); return }
        guard index + 1 < items.count else { return }
        load(index + 1, offset: 0)
    }

    func previous() {
        if let chapter = currentChapterIndex {
            if position - chapters[chapter].start > 3 || chapter == 0 { seek(to: chapters[chapter].start) }
            else { seek(to: chapters[chapter - 1].start) }
            return
        }
        if position > 5 || index == 0 { seek(to: 0) } else { load(index - 1, offset: 0) }
    }

    // MARK: Progress

    private func tick() {
        guard current != nil else { return }
        let time = player.currentTime().seconds
        if time.isFinite { position = time }
        if isPlaying, Date().timeIntervalSince(lastReport) > 10 { report("playing") }
        if isPlaying { TVStats.shared.add(0.5 * Double(rate)) }
        let fadeSeconds = Self.crossfadeSeconds
        if fadeSeconds > 0, isPlaying, fadeOutgoing == nil, let item = current, !item.isBook, repeatMode != .one, duration > 0 {
            let following = index + 1 < items.count ? index + 1 : (repeatMode == .all ? 0 : nil)
            let length = min(fadeSeconds, duration / 3)
            if let following, position > 1, duration - position <= length { load(following, offset: 0, fade: length) }
        }
        if let deadline = sleepDeadline, Date() >= deadline { pause(); clearSleep() }
        if sleepAtEnd, isPlaying {
            let end = min(currentChapter?.end ?? duration, duration)
            if position >= end - 0.6 { pause(); clearSleep() }
        }
    }

    // MARK: Crossfade

    private func startFade(outgoing: AVPlayer, target: Float, length: Double) {
        fadeOutgoing = outgoing
        fadeTarget = target
        fadeLength = max(0.5, length)
        fadeStart = Date()
        fadeStartVolume = outgoing.volume
        fadeTimer?.invalidate()
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.fadeStep() }
        }
    }

    private func fadeStep() {
        guard let outgoing = fadeOutgoing else { finishFade(); return }
        let t = min(1, Date().timeIntervalSince(fadeStart) / fadeLength)
        player.volume = fadeTarget * Float(t)
        outgoing.volume = fadeStartVolume * Float(1 - t)
        if t >= 1 { finishFade() }
    }

    private func finishFade() {
        guard fadeOutgoing != nil || fadeTimer != nil else { return }
        fadeTimer?.invalidate()
        fadeTimer = nil
        if let outgoing = fadeOutgoing {
            outgoing.pause()
            outgoing.replaceCurrentItem(with: nil)
            outgoing.volume = 1
        }
        fadeOutgoing = nil
        player.volume = fadeTarget
    }

    // MARK: Queue, shuffle, repeat

    var upNext: [TVPlayItem] { items.indices.contains(index) ? Array(items[(index + 1)...]) : [] }

    func jump(to newIndex: Int) {
        guard items.indices.contains(newIndex) else { return }
        load(newIndex, offset: 0)
    }

    func removeFromQueue(_ id: String) {
        guard let removed = items.firstIndex(where: { $0.id == id }), removed != index else { return }
        items.remove(at: removed)
        originalItems.removeAll { $0.id == id }
        if removed < index { index -= 1 }
    }

    func playNext(_ id: String) {
        guard let from = items.firstIndex(where: { $0.id == id }), from != index else { return }
        let item = items.remove(at: from)
        if from < index { index -= 1 }
        items.insert(item, at: index + 1)
    }

    func toggleShuffle() {
        guard let now = current else { return }
        shuffle.toggle()
        if shuffle {
            var rest = items
            rest.remove(at: index)
            items = [now] + rest.shuffled()
            index = 0
        } else {
            items = originalItems
            index = items.firstIndex(of: now) ?? 0
        }
    }

    func cycleRepeat() { repeatMode = repeatMode.next }

    // MARK: Speed, sleep timer

    func cycleSpeed() {
        let next = Self.speeds.firstIndex(of: rate).map { Self.speeds[($0 + 1) % Self.speeds.count] } ?? 1
        setRate(next)
    }

    func setRate(_ value: Float) {
        rate = value
        player.defaultRate = value
        if isPlaying { player.rate = value }
        updateNowPlaying()
    }

    func setSleep(_ option: TVSleepOption?) {
        clearSleep()
        switch option {
        case .minutes(let m): sleepDeadline = Date().addingTimeInterval(TimeInterval(m * 60))
        case .endOfChapter: sleepAtEnd = true
        case nil: break
        }
    }

    private func clearSleep() { sleepDeadline = nil; sleepAtEnd = false }

    var sleepActive: Bool { sleepDeadline != nil || sleepAtEnd }

    // MARK: Favourites and lyrics

    func isFavourite(_ item: TVPlayItem) -> Bool { (ratings[item.id] ?? item.rating ?? 0) >= 9 }

    func toggleFavourite() {
        guard let server, let item = current else { return }
        let make = !isFavourite(item)
        ratings[item.id] = make ? 10 : 0
        Task { [weak self] in
            do { try await server.rate(item.id, rating: make ? 10 : nil) } catch { self?.ratings[item.id] = nil }
        }
    }

    private func loadLyrics(_ item: TVPlayItem) {
        lyrics = nil
        guard !item.isBook, let key = item.lyricsKey, let server else { return }
        Task { [weak self] in
            guard let text = try? await server.lyricsText(streamKey: key), let parsed = Lyrics.parse(text),
                  self?.current?.id == item.id else { return }
            self?.lyrics = parsed
        }
    }

    private func report(_ state: String) {
        guard let server, let item = current else { return }
        lastReport = Date()
        let time = position
        Task { try? await server.timeline(ratingKey: item.id, state: state, time: time, duration: item.duration) }
    }

    // MARK: System integration

    private func loadArtwork(_ item: TVPlayItem) {
        artwork = nil
        artworkTask?.cancel()
        guard let server, let url = server.imageURL(item.thumb, size: 1024) else { return }
        artworkTask = Task { [weak self] in
            guard let data = try? await PlexHTTP.send(URLRequest(url: url)), let image = UIImage(data: data),
                  !Task.isCancelled else { return }
            self?.artwork = image
            self?.tint = TVTheme.tint(from: image)
            self?.updateNowPlaying()
        }
    }

    private func updateNowPlaying() {
        guard let item = current else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentChapter?.title ?? item.title,
            MPMediaItemPropertyArtist: currentChapter != nil ? item.title : item.subtitle,
            MPMediaItemPropertyPlaybackDuration: item.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
        ]
        if let artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        func handle(_ command: MPRemoteCommand, _ action: @escaping @MainActor (TVPlayer) -> Void) {
            command.isEnabled = true
            command.addTarget { [weak self] _ in
                Task { @MainActor in if let self { action(self) } }
                return .success
            }
        }
        handle(center.playCommand) { $0.play() }
        handle(center.pauseCommand) { $0.pause() }
        handle(center.togglePlayPauseCommand) { $0.togglePlayPause() }
        handle(center.nextTrackCommand) { $0.next() }
        handle(center.previousTrackCommand) { $0.previous() }
        center.skipForwardCommand.preferredIntervals = [30]
        center.skipBackwardCommand.preferredIntervals = [15]
        handle(center.skipForwardCommand) { $0.skip(by: 30) }
        handle(center.skipBackwardCommand) { $0.skip(by: -15) }
        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let time = event.positionTime
            Task { @MainActor in self?.seek(to: time) }
            return .success
        }
    }
}
