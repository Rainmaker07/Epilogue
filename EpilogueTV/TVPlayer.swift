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
    var url: URL
    let mimeType: String?
    var lyricsKey: String? = nil
    var rating: Double? = nil
    var gain: Double? = nil
    var isBook = false
    /// For audiobooks: the book this file belongs to, and where the file starts on the book's timeline.
    var bookID: String? = nil
    var bookStart: TimeInterval = 0
    /// Where the file is on the server, whatever address that has.
    var partKey: String? = nil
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
    private(set) var position: TimeInterval = 0 {
        didSet { refreshChapterIndex() }
    }
    private(set) var isPlaying = false
    private(set) var artwork: UIImage?
    private(set) var tint: Color = TVTheme.defaultTint
    private(set) var chapters: [Chapter] = [] {
        didSet { refreshChapterIndex() }
    }
    /// Stored, so views only redraw when the chapter changes rather than twice a second.
    private(set) var currentChapterIndex: Int?
    /// A playback problem to show on screen.
    var errorMessage: String?
    /// Lets the library update its progress ring while a book plays.
    @ObservationIgnored var onBookProgress: ((String, Double) -> Void)?
    /// Waits for the network and looks up the server's current address.
    @ObservationIgnored var reconnect: (() async -> Void)?
    var showsNowPlaying = false
    private(set) var shuffle = false
    private(set) var repeatMode: RepeatMode = .off
    private(set) var rate: Float = 1
    private(set) var lyrics: Lyrics?
    private(set) var ratings: [String: Double] = [:]
    private(set) var sleepDeadline: Date?
    private(set) var sleepAtEnd = false
    @ObservationIgnored private var sleepStop: TimeInterval?
    /// The item the player actually has open; progress is only ever reported for this one.
    @ObservationIgnored private var loadedItem: TVPlayItem?
    // While a seek is under way the player still reports the old time (or 0), so `position` keeps the target.
    @ObservationIgnored private var seekToken = 0
    @ObservationIgnored private var seekPending = false
    @ObservationIgnored private var seekStarted = Date.distantPast
    // Recovery after a stream fails.
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var failObserver: NSObjectProtocol?
    @ObservationIgnored private var skipMimeHint = false
    @ObservationIgnored private var itemStarted = false
    @ObservationIgnored private var needsReload = false
    @ObservationIgnored private var failureCount = 0
    @ObservationIgnored private var lastFailure = Date.distantPast
    @ObservationIgnored private weak var lastFailedItem: AVPlayerItem?
    /// The queue played to its very end.
    @ObservationIgnored private var atEnd = false
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var artworkThumb: String?
    /// The file the current chapter list was read from.
    @ObservationIgnored private var chapterItemID: String?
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

    var currentChapter: Chapter? {
        guard let index = currentChapterIndex, chapters.indices.contains(index) else { return nil }
        return chapters[index]
    }

    private func refreshChapterIndex() {
        let found = chapters.count > 1 ? (chapters.lastIndex { $0.start <= position + 0.25 } ?? 0) : nil
        if found != currentChapterIndex { currentChapterIndex = found }
    }

    /// Where the listener is on the whole book's timeline.
    var bookPosition: TimeInterval { (current?.bookStart ?? 0) + position }
    var currentBookID: String? { current?.bookID }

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
        found = found.clamped(to: item.duration)
        return found.count > 1 ? found : []
    }

    init() {
        configureRemoteCommands()
        observeAudioSession()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    static func item(for track: PlexMetadata, server: PlexServer, title: String? = nil, subtitle: String, thumb: String?, isBook: Bool = false,
                     bookID: String? = nil, bookStart: TimeInterval = 0) -> TVPlayItem? {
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
        item.bookID = bookID
        item.bookStart = bookStart
        item.partKey = part.key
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
        report("stopped")           // the old item, before it is replaced
        loadedItem = nil
        TVStats.shared.flush()
        self.server = server
        self.items = items
        originalItems = items
        shuffle = false
        failureCount = 0
        skipMimeHint = false
        errorMessage = nil
        clearSleep()
        load(index, offset: offset)
        showsNowPlaying = true
    }

    func stop() {
        report("stopped")
        loadedItem = nil
        TVStats.shared.flush()
        finishFade()
        removeObservers()
        idle.pause()
        player.pause()
        player.replaceCurrentItem(with: nil)
        items = []
        originalItems = []
        chapters = []
        position = 0
        isPlaying = false
        showsNowPlaying = false
        artwork = nil
        artworkThumb = nil
        clearSleep()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func prepareSession() {
        if !sessionReady {
            sessionReady = true
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        }
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    private func removeObservers() {
        statusObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        endObserver = nil
        failObserver = nil
    }

    /// Makes `newIndex` the current item. `autoplay` is false when a failed stream is reopened while paused.
    private func load(_ newIndex: Int, offset: TimeInterval, fade: Double = 0, autoplay: Bool = true) {
        guard items.indices.contains(newIndex) else { return }
        report("stopped")
        prepareSession()
        removeObservers()
        let item = items[newIndex]
        let playerItem = AVPlayerItem(asset: PlexStreamLoader.makeAsset(url: item.url, mime: skipMimeHint ? nil : item.mimeType))
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.itemEnded() }
        }
        failObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: playerItem, queue: .main
        ) { [weak self] note in
            guard let failed = note.object as? AVPlayerItem else { return }
            MainActor.assumeIsolated { self?.itemFailed(failed) }
        }
        statusObserver = playerItem.observe(\.status, options: [.new]) { [weak self] observed, _ in
            guard observed.status == .failed else { return }
            Task { @MainActor in self?.itemFailed(observed) }
        }
        finishFade()
        var outgoing: AVPlayer?
        if fade > 0, player.currentItem != nil {
            outgoing = player
            swap(&player, &idle)        // the other player becomes the active one
        }
        let sameItem = chapterItemID == item.id && chapters.count > 1
        index = newIndex
        loadedItem = item
        itemStarted = false
        needsReload = false
        atEnd = false
        player.replaceCurrentItem(with: playerItem)
        if !item.isBook, EQSettings.shared.enabled { Task { await EQTap.attach(to: playerItem) } }
        if !sameItem { chapters = []; chapterItemID = item.id }
        position = offset
        let token = beginSeek()
        if offset > 1 {
            player.seek(to: CMTime(seconds: offset, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
                guard finished else { return }
                Task { @MainActor in self?.endSeek(token) }
            }
        } else {
            endSeek(token)
        }
        let targetVolume: Float = item.isBook || !Self.levelingEnabled ? 1 : Float(min(1, pow(10, (item.gain ?? 0) / 20)))
        fadeTarget = targetVolume
        player.volume = outgoing == nil ? targetVolume : 0
        player.defaultRate = rate
        if autoplay {
            player.playImmediately(atRate: rate)
            isPlaying = true
        } else {
            player.pause()
            isPlaying = false
        }
        if let outgoing { startFade(outgoing: outgoing, target: targetVolume, length: fade) }
        loadArtwork(item)
        loadLyrics(item)
        if !sameItem, items.count == 1, item.mimeType == "audio/mp4", let server {
            Task { [weak self] in
                let found = await Self.loadChapters(for: item, server: server)
                guard let self, self.current?.id == item.id else { return }
                self.chapters = found
                if self.sleepAtEnd { self.sleepStop = self.currentChapter?.end }
                self.updateNowPlaying()
            }
        }
        updateNowPlaying()
        if autoplay { report("playing") }
    }

    /// The same server now has another address: use it for everything still to come.
    func adopt(_ newServer: PlexServer) {
        guard let server, server.machineIdentifier == newServer.machineIdentifier, server != newServer else { return }
        self.server = newServer
        func moved(_ item: TVPlayItem) -> TVPlayItem {
            guard let key = item.partKey else { return item }
            var item = item
            item.url = newServer.streamURL(partKey: key)
            return item
        }
        items = items.map(moved)
        originalItems = originalItems.map(moved)
        loadedItem = loadedItem.map(moved)
    }

    private func itemFailed(_ item: AVPlayerItem) {
        guard player.currentItem === item, lastFailedItem !== item, current != nil else { return }
        lastFailedItem = item
        if Date().timeIntervalSince(lastFailure) > 60 { failureCount = 0 }
        lastFailure = Date()
        failureCount += 1
        // A wrong file-type hint can fail a good file right away; a dropped connection just needs reopening.
        if failureCount <= 2 {
            if !itemStarted { skipMimeHint.toggle() }
            let offset = position
            Task {
                await self.reconnect?()         // the server may have another address by now
                // Something else was opened, or this was reopened by hand in the meantime.
                guard self.player.currentItem === item, self.current != nil else { return }
                self.load(self.index, offset: offset, autoplay: self.isPlaying)
            }
            return
        }
        needsReload = true
        isPlaying = false
        updateNowPlaying()
        report("paused")
        let reason = item.error?.localizedDescription ?? "The stream stopped."
        errorMessage = "Couldn't play \"\(current?.title ?? "this file")\". \(reason)"
    }

    private func itemEnded() {
        if let server, let finished = loadedItem {
            Task { try? await server.scrobble(finished.id) }
            if let book = finished.bookID, index == items.count - 1 { onBookProgress?(book, 1) }
        }
        loadedItem = nil            // scrobbled: a late position report would undo it
        TVStats.shared.flush()
        let stopHere = sleepAtEnd && chapters.count < 2
        if stopHere { clearSleep() }
        if repeatMode == .one {
            load(index, offset: 0, autoplay: !stopHere)
        } else if index + 1 < items.count {
            load(index + 1, offset: 0, autoplay: !stopHere)
        } else if repeatMode == .all, !items.isEmpty {
            load(0, offset: 0, autoplay: !stopHere)
        } else {
            atEnd = true
            isPlaying = false
            clearSleep()
            updateNowPlaying()
        }
    }

    private func beginSeek() -> Int {
        seekToken += 1
        seekPending = true
        seekStarted = Date()
        return seekToken
    }

    private func endSeek(_ token: Int) {
        if token == seekToken { seekPending = false }
    }

    // MARK: Transport

    func play() {
        guard current != nil else { return }
        prepareSession()
        resumeAfterInterruption = false
        // A sleep timer that ran out while paused must not stop playback again straight away.
        if let sleepDeadline, sleepDeadline <= Date() { clearSleep() }
        if atEnd {
            load(0, offset: 0)
            return
        }
        if needsReload || player.currentItem == nil || player.currentItem?.status == .failed {
            failureCount = 0
            load(index, offset: position)
            return
        }
        player.playImmediately(atRate: rate)
        isPlaying = true
        updateNowPlaying()
        report("playing")
    }

    func pause() {
        resumeAfterInterruption = false
        finishFade()
        idle.pause()
        player.pause()
        isPlaying = false
        TVStats.shared.flush()
        updateNowPlaying()
        report("paused")
    }

    func togglePlayPause() { isPlaying ? pause() : play() }

    func skip(by seconds: TimeInterval) { seek(to: position + seconds) }

    func seek(to time: TimeInterval) {
        guard current != nil else { return }
        finishFade()
        let target = min(max(0, time), max(0, duration - 0.5))
        position = target
        atEnd = false
        if needsReload || player.currentItem == nil || player.currentItem?.status == .failed {
            failureCount = 0
            load(index, offset: target, autoplay: isPlaying)
        } else {
            let token = beginSeek()
            player.seek(to: CMTime(seconds: target, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
                guard finished else { return }
                Task { @MainActor in self?.endSeek(token) }
            }
        }
        if sleepAtEnd { sleepStop = currentChapter?.end ?? duration }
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
        guard let item = current else { return }
        if let deadline = sleepDeadline, Date() >= deadline {
            if isPlaying { pause() }
            clearSleep()
        }
        guard let playing = player.currentItem, playing.status != .failed, !atEnd, !needsReload else { return }
        let time = player.currentTime().seconds
        if seekPending {
            // Arrived (or, as a safety net, the seek never reported back): trust the player's time again.
            let audible = player.timeControlStatus == .playing
            if time.isFinite, abs(time - position) < 3 || (audible && Date().timeIntervalSince(seekStarted) > 5) { seekPending = false }
        }
        let chapterBefore = currentChapterIndex
        if !seekPending, time.isFinite { position = time }
        if chapterBefore != currentChapterIndex { updateNowPlaying() }
        guard isPlaying, player.timeControlStatus == .playing else { return }
        itemStarted = true
        TVStats.shared.add(0.5 * Double(rate), bookID: item.bookID, position: bookPosition)
        if Date().timeIntervalSince(lastReport) > 10 { report("playing") }
        if sleepAtEnd, let stop = sleepStop, position >= min(stop, duration) - 0.6 * Double(rate) {
            pause()
            clearSleep()
            return
        }
        let fadeSeconds = Self.crossfadeSeconds
        if fadeSeconds > 0, !sleepAtEnd, fadeOutgoing == nil, !item.isBook, repeatMode != .one, duration > 0 {
            let following = index + 1 < items.count ? index + 1 : (repeatMode == .all ? 0 : nil)
            let length = min(fadeSeconds, duration / 3)
            if let following, position > 1, duration - position <= length {
                if let server { Task { try? await server.scrobble(item.id) } }
                loadedItem = nil
                load(following, offset: 0, fade: length)
            }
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
        case .endOfChapter:
            sleepAtEnd = true
            sleepStop = currentChapter?.end ?? duration
        case nil: break
        }
    }

    private func clearSleep() { sleepDeadline = nil; sleepAtEnd = false; sleepStop = nil }

    var sleepActive: Bool { sleepDeadline != nil || sleepAtEnd }

    // MARK: Favourites and lyrics

    func isFavourite(_ item: TVPlayItem) -> Bool { (ratings[item.id] ?? item.rating ?? 0) >= 9 }

    func toggleFavourite() {
        guard let server, let item = current else { return }
        let make = !isFavourite(item)
        let before = ratings[item.id]
        ratings[item.id] = make ? 10 : 0
        Task { [weak self] in
            do { try await server.rate(item.id, rating: make ? 10 : nil) } catch { self?.ratings[item.id] = before }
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
        guard let server, let item = loadedItem, !atEnd else { return }
        lastReport = Date()
        let time = position
        if let book = item.bookID {
            let total = items.reduce(0) { $0 + $1.duration }
            if total > 0, item.bookStart + time > 1 { onBookProgress?(book, (item.bookStart + time) / total) }
        }
        Task { try? await server.timeline(ratingKey: item.id, state: state, time: time, duration: item.duration) }
    }

    // MARK: System integration

    private func loadArtwork(_ item: TVPlayItem) {
        // Songs from the same album share a cover: keep it instead of blinking.
        if item.thumb == artworkThumb, artwork != nil { return }
        artworkThumb = item.thumb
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

    /// Pauses for calls, Siri or unplugged headphones, and only resumes if it was playing before.
    private func observeAudioSession() {
        let center = NotificationCenter.default
        _ = center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init(rawValue:))
            MainActor.assumeIsolated {
                guard let self else { return }
                switch type {
                case .began?:
                    if self.isPlaying {
                        self.pause()
                        self.resumeAfterInterruption = true
                    }
                case .ended?:
                    if options?.contains(.shouldResume) == true, self.resumeAfterInterruption { self.play() }
                    self.resumeAfterInterruption = false
                default:
                    break
                }
            }
        }
        _ = center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            guard reason == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated {
                if self?.isPlaying == true { self?.pause() }
            }
        }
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
