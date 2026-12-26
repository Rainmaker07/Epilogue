import AVFoundation
import MediaPlayer
import Observation
import UIKit

struct PlayableTrack: Hashable {
    let id: String
    let title: String
    var url: URL
    let mimeType: String?
    let duration: TimeInterval
    let start: TimeInterval
    /// Where the file is on the server, whatever address that has.
    var partKey: String?
    var end: TimeInterval { start + duration }
}

enum SleepTimerMode: Hashable {
    case minutes(Int)
    case endOfChapter
}

/// Plays one book at a time. A book is a sequence of files (tracks) on one continuous timeline;
/// chapters come from the files themselves (one file per chapter) or from chapters embedded in an M4B.
@MainActor @Observable
final class PlayerEngine {
    private(set) var book: Book?
    private(set) var tracks: [PlayableTrack] = []
    private(set) var chapters: [Chapter] = [] { didSet { refreshChapterIndex() } }
    /// Changes only when playback crosses into another chapter, so views that show the chapter don't redraw every half second.
    private(set) var currentChapterIndex: Int?
    private(set) var currentTrackIndex = 0
    private(set) var position: TimeInterval = 0 { didSet { refreshChapterIndex() } }
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var isLoading = false
    private(set) var rate: Float = 1
    private(set) var sleepMode: SleepTimerMode?
    private(set) var sleepDeadline: Date?
    private(set) var sleepChapterEnd: TimeInterval?
    private(set) var artwork: UIImage?
    private(set) var coverURL: URL?
    /// True while the audiobook player owns the lock screen controls (music is the other owner).
    private(set) var isActive = false
    @ObservationIgnored var onActivate: (() -> Void)?
    /// Shows a playback problem to the user.
    @ObservationIgnored var onError: ((String) -> Void)?
    /// Waits for the network and looks up the server's current address.
    @ObservationIgnored var reconnect: (() async -> Void)?
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    // Recovery after a stream fails.
    @ObservationIgnored private var skipMimeHint = false
    @ObservationIgnored private var itemStarted = false
    @ObservationIgnored private var needsReload = false
    @ObservationIgnored private var failureCount = 0
    @ObservationIgnored private var lastFailure = Date.distantPast
    @ObservationIgnored private weak var lastFailedItem: AVPlayerItem?
    // While a seek is under way the player still reports the old time (or 0), so `position` keeps the target.
    @ObservationIgnored private var seekToken = 0
    @ObservationIgnored private var seekPending = false
    @ObservationIgnored private var seekStarted = Date.distantPast
    /// Whether playback should begin once the current file is ready.
    @ObservationIgnored private var wantsPlay = false
    /// The book played to its very end.
    @ObservationIgnored private var atEnd = false
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var startRequest = 0
    @ObservationIgnored private var watchdog: Task<Void, Never>?

    private let player = AVPlayer()
    @ObservationIgnored private var server: PlexServer?
    @ObservationIgnored private var progressStore: ProgressStore?
    @ObservationIgnored private var progressKey = ""
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var failObserver: NSObjectProtocol?
    @ObservationIgnored private var lastSync = Date.distantPast
    @ObservationIgnored private var pausedAt: Date?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var nowPlayingChapter = -1
    @ObservationIgnored private var stats: StatsStore?
    @ObservationIgnored private let shake = ShakeDetector()
    @ObservationIgnored private var sleepMinutes = 30
    @ObservationIgnored private let activities = LiveActivityManager()

    static var skipBackInterval: TimeInterval {
        let value = UserDefaults.standard.double(forKey: "player.skipBack")
        return value > 0 ? value : 15
    }

    static var skipForwardInterval: TimeInterval {
        let value = UserDefaults.standard.double(forKey: "player.skipForward")
        return value > 0 ? value : 30
    }

    static var liveActivityEnabled: Bool {
        UserDefaults.standard.object(forKey: "player.liveActivity") as? Bool ?? true
    }

    static var shakeExtend: Bool {
        UserDefaults.standard.object(forKey: "player.shakeExtend") as? Bool ?? true
    }

    static var smartRewind: Bool {
        UserDefaults.standard.object(forKey: "player.smartRewind") as? Bool ?? true
    }

    init() {
        let savedRate = UserDefaults.standard.double(forKey: "player.rate")
        rate = savedRate > 0 ? Float(savedRate) : 1
        player.automaticallyWaitsToMinimizeStalling = true
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
        configureRemoteCommands()
        observeAudioSession()
        shake.onShake = { [weak self] in self?.handleShake() }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    // MARK: - Derived state

    var duration: TimeInterval { tracks.last?.end ?? 0 }
    var remaining: TimeInterval { max(0, duration - position) }
    var remainingAtRate: TimeInterval { remaining / Double(max(rate, 0.1)) }

    private func refreshChapterIndex() {
        let index = chapters.isEmpty ? nil : chapters.lastIndex { $0.start <= position + 0.25 } ?? 0
        if index != currentChapterIndex { currentChapterIndex = index }
    }

    var currentChapter: Chapter? {
        guard let index = currentChapterIndex, chapters.indices.contains(index) else { return nil }
        return chapters[index]
    }

    var sleepRemaining: TimeInterval? {
        if let sleepDeadline { return max(0, sleepDeadline.timeIntervalSinceNow) }
        if let sleepChapterEnd { return max(0, (sleepChapterEnd - position) / Double(max(rate, 0.1))) }
        return nil
    }

    // MARK: - Loading

    func start(_ book: Book, model: AppModel, from startOverride: TimeInterval? = nil) async {
        startRequest += 1
        let request = startRequest
        if self.book?.id == book.id {
            isLoading = false
            // Already open: jumping to a chapter or bookmark needs no new lookup, and keeps the sleep timer.
            if let startOverride { seek(to: startOverride, play: true) } else if !isPlaying { play() }
            return
        }
        guard let server = model.server else { return }
        isLoading = true
        defer { if request == startRequest { isLoading = false } }
        do {
            let raw = try await model.tracks(for: book)
            // Another book was chosen while this one's files were being looked up.
            guard request == startRequest else { return }
            guard !raw.isEmpty else {
                model.errorMessage = "This book has no playable files."
                return
            }
            let start = startOverride ?? model.resumePosition(for: book, tracks: raw)
            load(
                book: book, tracks: raw, server: server, startAt: start,
                progressStore: model.progress, stats: model.stats, progressKey: model.key(book.id),
                coverURL: model.imageURL(book.thumb, size: 1024),
                localFile: { [downloads = model.downloads, key = model.key(book.id)] trackID in
                    downloads.localURL(bookKey: key, trackID: trackID)
                }
            )
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }

    private func load(
        book: Book, tracks raw: [PlexMetadata], server: PlexServer, startAt: TimeInterval,
        progressStore: ProgressStore, stats: StatsStore, progressKey: String, coverURL: URL?,
        localFile: (String) -> URL?
    ) {
        var list: [PlayableTrack] = []
        var offset: TimeInterval = 0
        for track in raw {
            guard let part = track.part else { continue }
            list.append(PlayableTrack(
                id: track.ratingKey,
                title: track.title.nonEmpty ?? "Part \(list.count + 1)",
                url: localFile(track.ratingKey) ?? server.streamURL(partKey: part.key),
                mimeType: Self.mimeType(container: part.container ?? track.media.first?.container, file: part.file),
                duration: track.seconds,
                start: offset,
                partKey: part.key
            ))
            offset += track.seconds
        }
        guard !list.isEmpty else {
            onError?("This book has no playable files.")
            return
        }

        if self.book != nil { syncProgress(state: "stopped") }
        skipMimeHint = false
        failureCount = 0
        atEnd = false
        pausedAt = nil
        generation += 1
        self.book = book
        self.server = server
        self.progressStore = progressStore
        self.stats = stats
        self.progressKey = progressKey
        self.coverURL = coverURL
        setSleepTimer(nil)

        tracks = list
        chapters = list.enumerated().map { pair in
            Chapter(id: pair.offset, title: pair.element.title, start: pair.element.start, end: pair.element.end)
        }

        let startPosition = startAt >= offset - 5 ? 0 : max(0, startAt)
        position = startPosition
        let index = trackIndex(for: startPosition)
        try? AVAudioSession.sharedInstance().setActive(true)
        loadItem(at: index, localTime: startPosition - list[index].start, autoplay: true)
        loadArtwork()
        updateNowPlaying()

        if list.count == 1 {
            let trackID = list[0].id
            Task { await self.loadSingleFileChapters(trackID: trackID) }
        }
    }

    /// The same server now has another address (left home, or came back): use it for everything still to come.
    func adopt(_ newServer: PlexServer) {
        guard let server, server.machineIdentifier == newServer.machineIdentifier, server != newServer else { return }
        self.server = newServer
        tracks = tracks.map { track in
            guard !track.url.isFileURL, let key = track.partKey else { return track }
            var moved = track
            moved.url = newServer.streamURL(partKey: key)
            return moved
        }
    }

    /// Plain-language reason a stream failed (never includes the access token).
    nonisolated static func describe(_ item: AVPlayerItem) -> String {
        var parts: [String] = []
        if let error = item.error as NSError? {
            parts.append(error.localizedDescription)
            parts.append("\(error.domain) \(error.code)")
        }
        if let event = item.errorLog()?.events.last {
            if event.errorStatusCode != 0 { parts.append("server answered HTTP \(event.errorStatusCode)") }
            if let comment = event.errorComment, !comment.isEmpty { parts.append(comment) }
        }
        let host = PlexStreamLoader.realURL(of: item.asset)?.host ?? "unknown host"
        parts.append("from \(host)")
        return parts.joined(separator: " · ")
    }

    private func itemFailed(_ item: AVPlayerItem, index: Int) {
        guard player.currentItem === item, lastFailedItem !== item, tracks.indices.contains(index) else { return }
        lastFailedItem = item
        if Date().timeIntervalSince(lastFailure) > 60 { failureCount = 0 }
        lastFailure = Date()
        failureCount += 1
        // A wrong file-type hint can make a good file fail right away: retry with AVPlayer working it out.
        // A connection that drops mid-book just needs reopening at the current spot.
        if failureCount <= 2 {
            if !itemStarted { skipMimeHint.toggle() }
            let isLocal = tracks[index].url.isFileURL
            let token = generation
            Task {
                // The server may have another address by now.
                if !isLocal { await self.reconnect?() }
                // Something else was opened, or this was reopened by hand in the meantime.
                guard token == self.generation, self.player.currentItem === item, self.tracks.indices.contains(index) else { return }
                self.loadItem(at: index, localTime: max(0, self.position - self.tracks[index].start), autoplay: self.wantsPlay)
            }
            return
        }
        needsReload = true
        isPlaying = false
        isBuffering = false
        wantsPlay = false
        syncProgress(state: "paused")
        updateNowPlaying()
        onError?("Couldn't play this book: \(Self.describe(item))")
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

    private func loadItem(at index: Int, localTime: TimeInterval, autoplay: Bool) {
        guard tracks.indices.contains(index) else { return }
        wantsPlay = autoplay
        needsReload = false
        itemStarted = false
        let seek = beginSeek()
        player.pause()
        let track = tracks[index]
        let item = AVPlayerItem(asset: PlexStreamLoader.makeAsset(url: track.url, mime: skipMimeHint ? nil : track.mimeType))
        watchdog?.cancel()
        if autoplay, !track.url.isFileURL {
            watchdog = Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self, self.player.currentItem === item, self.wantsPlay,
                      self.player.timeControlStatus != .playing, item.status != .failed else { return }
                let reason = self.player.reasonForWaitingToPlay?.rawValue ?? "none"
                let check = await PlexHTTP.probe(track.url)
                guard self.player.currentItem === item, self.wantsPlay, self.player.timeControlStatus != .playing else { return }
                self.isBuffering = false
                self.onError?("Still not playing after 15 seconds. Server check: \(check). Player status: \(item.status.rawValue), waiting reason: \(reason).")
            }
        }
        item.audioTimePitchAlgorithm = .spectral
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in self?.itemFailed(item, index: index) }
        }

        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackDidEnd() }
        }
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        failObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] note in
            guard let failed = note.object as? AVPlayerItem else { return }
            MainActor.assumeIsolated { self?.itemFailed(failed, index: index) }
        }

        player.replaceCurrentItem(with: item)
        currentTrackIndex = index
        isBuffering = true
        let token = generation
        Task {
            if localTime > 0.5 {
                let finished = await self.player.seek(
                    to: CMTime(seconds: localTime, preferredTimescale: 1000),
                    toleranceBefore: .zero, toleranceAfter: .zero
                )
                if finished { self.endSeek(seek) }
            } else {
                self.endSeek(seek)
            }
            // Paused, stopped or moved on while this file was opening: don't start it.
            guard token == self.generation, self.player.currentItem === item, self.wantsPlay else { return }
            if !self.isPlaying || self.player.timeControlStatus == .paused { self.startPlayback() }
        }
    }

    private func loadArtwork() {
        artwork = nil
        guard let coverURL else { return }
        let token = generation
        Task {
            let image = await ImagePipeline.shared.image(for: coverURL)
            guard token == self.generation else { return }
            self.artwork = image
            if let image { SharedStorage.saveCover(image, name: "now-playing.jpg") }
            self.updateNowPlaying()
        }
    }

    private func loadSingleFileChapters(trackID: String) async {
        let token = generation
        guard let track = tracks.first else { return }
        let found = await Self.chapters(trackID: trackID, server: server, url: track.url, mime: track.mimeType)
        guard token == generation, found.count > 1 else { return }
        chapters = found.clamped(to: duration)
        if sleepMode == .endOfChapter { sleepChapterEnd = currentChapter?.end }
        updateNowPlaying()
    }

    private final class ChapterBox { let list: [Chapter]; init(_ list: [Chapter]) { self.list = list } }
    nonisolated private static let chapterCache = NSCache<NSString, ChapterBox>()

    /// Chapters of a single-file book. Titles come from the file itself first, then Plex's list, then AVFoundation.
    nonisolated static func chapters(trackID: String, server: PlexServer?, url: URL, mime: String?) async -> [Chapter] {
        if let hit = chapterCache.object(forKey: trackID as NSString) { return hit.list }
        var found = await MP4Chapters.read(url: url)
        if found.count < 2, let server, let meta = try? await server.cachedList(
            "/library/metadata/\(trackID)", [("includeChapters", "1")], suffix: "chapters-\(trackID)"
        ).first {
            found = []
            for (index, chapter) in meta.chapters.enumerated() {
                guard let start = chapter.startTimeOffset, let end = chapter.endTimeOffset, end > start else { continue }
                found.append(Chapter(
                    id: index,
                    title: chapter.tag?.nonEmpty ?? "Chapter \(index + 1)",
                    start: TimeInterval(start) / 1000,
                    end: TimeInterval(end) / 1000
                ))
            }
        }
        if found.count < 2 { found = await embeddedChapters(url: url, mimeType: mime) }
        if found.count > 1 { chapterCache.setObject(ChapterBox(found), forKey: trackID as NSString) }
        return found
    }

    nonisolated static func embeddedChapters(url: URL, mimeType: String?) async -> [Chapter] {
        let asset = PlexStreamLoader.makeAsset(url: url, mime: mimeType)
        guard let groups = try? await asset.loadChapterMetadataGroups(
            bestMatchingPreferredLanguages: Locale.preferredLanguages
        ), !groups.isEmpty else { return [] }

        var result: [Chapter] = []
        for (index, group) in groups.enumerated() {
            let start = group.timeRange.start.seconds
            let end = start + group.timeRange.duration.seconds
            var title = "Chapter \(index + 1)"
            if let item = AVMetadataItem.metadataItems(from: group.items, filteredByIdentifier: .commonIdentifierTitle).first,
               let value = try? await item.load(.stringValue), !value.isEmpty {
                title = value
            }
            if start.isFinite, end.isFinite {
                result.append(Chapter(id: index, title: title, start: start, end: end))
            }
        }
        return result
    }

    static func mimeType(container: String?, file: String?) -> String? {
        let ext = (container ?? file.map { URL(fileURLWithPath: $0).pathExtension } ?? "").lowercased()
        switch ext {
        case "m4b", "m4a", "mp4", "mov", "alac": return "audio/mp4"
        case "mp3", "mpeg": return "audio/mpeg"
        case "aac": return "audio/aac"
        case "flac": return "audio/flac"
        case "wav": return "audio/wav"
        default: return nil
        }
    }

    // MARK: - Transport

    func play() {
        guard book != nil, tracks.indices.contains(currentTrackIndex) else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        if atEnd {
            pausedAt = nil
            seek(to: 0, play: true)
            return
        }
        if needsReload || player.currentItem == nil || player.currentItem?.status == .failed {
            pausedAt = nil
            failureCount = 0
            loadItem(at: currentTrackIndex, localTime: max(0, position - tracks[currentTrackIndex].start), autoplay: true)
            return
        }
        if let pausedAt, Self.smartRewind {
            let gap = Date().timeIntervalSince(pausedAt)
            let rewind: TimeInterval = gap > 3600 ? 30 : gap > 600 ? 20 : gap > 60 ? 10 : gap > 10 ? 3 : 0
            self.pausedAt = nil
            if rewind > 0 {
                seek(to: position - rewind, play: true)
                return
            }
        }
        pausedAt = nil
        startPlayback()
    }

    func activate() {
        guard !isActive else { return }
        isActive = true
        onActivate?()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
        try? session.setActive(true)
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.isEnabled = true
        center.skipForwardCommand.isEnabled = true
        center.changePlaybackRateCommand.isEnabled = true
    }

    /// Called when music takes over: pause and hand the lock screen to the other player.
    func deactivate() {
        wantsPlay = false
        resumeAfterInterruption = false
        guard isActive else { return }
        if isPlaying { pause() }
        isActive = false
    }

    private func startPlayback() {
        activate()
        // A sleep timer that ran out while paused must not stop playback again straight away.
        if let sleepDeadline, sleepDeadline <= Date() { setSleepTimer(nil) }
        wantsPlay = true
        resumeAfterInterruption = false
        player.playImmediately(atRate: rate)
        isPlaying = true
        updateNowPlaying()
    }

    func pause() {
        wantsPlay = false
        resumeAfterInterruption = false
        player.pause()
        isPlaying = false
        pausedAt = Date()
        syncProgress(state: "paused")
        updateNowPlaying()
    }

    func togglePlayPause() {
        isPlaying ? pause() : play()
    }

    func seek(to target: TimeInterval, play shouldPlay: Bool? = nil) {
        guard !tracks.isEmpty else { return }
        let playAfter = shouldPlay ?? isPlaying
        let clamped = min(max(0, target), max(0, duration - 0.5))
        let index = trackIndex(for: clamped)
        let local = clamped - tracks[index].start
        atEnd = false
        position = clamped
        if index != currentTrackIndex || player.currentItem == nil || needsReload || player.currentItem?.status == .failed {
            // A book that is still opening counts as playing.
            loadItem(at: index, localTime: local, autoplay: shouldPlay ?? (isPlaying || wantsPlay))
        } else {
            let token = beginSeek()
            player.seek(
                to: CMTime(seconds: local, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero
            ) { [weak self] finished in
                guard finished else { return }
                Task { @MainActor in self?.endSeek(token) }
            }
            if playAfter && !isPlaying { startPlayback() }
        }
        if let mode = sleepMode, mode == .endOfChapter { sleepChapterEnd = currentChapter?.end }
        updateNowPlaying()
    }

    func skip(by delta: TimeInterval) {
        seek(to: position + delta)
    }

    func skipBackward() { skip(by: -Self.skipBackInterval) }
    func skipForward() { skip(by: Self.skipForwardInterval) }

    func nextChapter() {
        guard let index = currentChapterIndex, index + 1 < chapters.count else { return }
        seek(to: chapters[index + 1].start)
    }

    func previousChapter() {
        guard let index = currentChapterIndex else { return }
        let chapter = chapters[index]
        if position - chapter.start > 3 || index == 0 {
            seek(to: chapter.start)
        } else {
            seek(to: chapters[index - 1].start)
        }
    }

    func jump(to chapter: Chapter) {
        seek(to: chapter.start, play: true)
    }

    func setRate(_ newRate: Float) {
        rate = newRate
        UserDefaults.standard.set(Double(newRate), forKey: "player.rate")
        player.defaultRate = newRate
        if isPlaying { player.rate = newRate }
        updateNowPlaying()
    }

    func setSleepTimer(_ mode: SleepTimerMode?) {
        sleepMode = mode
        player.volume = 1
        switch mode {
        case .minutes(let minutes)?:
            sleepMinutes = minutes
            sleepDeadline = Date().addingTimeInterval(TimeInterval(minutes * 60))
            sleepChapterEnd = nil
        case .endOfChapter?:
            sleepDeadline = nil
            sleepChapterEnd = currentChapter?.end
        case nil:
            sleepDeadline = nil
            sleepChapterEnd = nil
        }
        updateShakeMonitoring()
        refreshLiveActivity()
    }

    private func updateShakeMonitoring() {
        if sleepMode != nil && Self.shakeExtend { shake.start() } else { shake.stop() }
    }

    /// Shaking the phone while a sleep timer runs starts it over (or moves it to the end of the next chapter).
    private func handleShake() {
        guard isPlaying, sleepMode != nil, Self.shakeExtend else { return }
        extendSleepTimer()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// Restarts a minutes timer, or moves an end-of-chapter timer to the end of the next chapter.
    func extendSleepTimer() {
        guard let mode = sleepMode else { return }
        switch mode {
        case .minutes:
            setSleepTimer(.minutes(sleepMinutes))
        case .endOfChapter:
            guard let index = currentChapterIndex, index + 1 < chapters.count else { return }
            sleepChapterEnd = chapters[index + 1].end
            player.volume = 1
            refreshLiveActivity()
        }
    }

    /// Adds time to a running minutes timer; an end-of-chapter timer moves on by one chapter.
    func addSleepTime(minutes: Int) {
        guard let sleepDeadline else { extendSleepTimer(); return }
        self.sleepDeadline = max(sleepDeadline, Date()).addingTimeInterval(TimeInterval(minutes * 60))
        player.volume = 1
        refreshLiveActivity()
    }

    // MARK: - Live Activity

    private var sleepEndDate: Date? {
        if let sleepDeadline { return sleepDeadline }
        if let sleepChapterEnd {
            return Date().addingTimeInterval(max(0, (sleepChapterEnd - position) / Double(max(rate, 0.1))))
        }
        return nil
    }

    private func refreshLiveActivity() {
        guard let book, let end = sleepEndDate, Self.liveActivityEnabled else {
            activities.end()
            return
        }
        let chapter = currentChapter
        let chapterStart = chapter?.start ?? 0
        let chapterEnd = chapter?.end ?? duration
        let elapsed = max(0, position - chapterStart)
        let left = max(0, chapterEnd - position)
        let speed = Double(max(rate, 0.1))
        let now = Date()
        activities.update(
            attributes: PlaybackActivityAttributes(bookTitle: book.title, author: book.author, coverName: "now-playing.jpg"),
            state: PlaybackActivityAttributes.ContentState(
                chapter: chapter?.title ?? book.title,
                isPlaying: isPlaying,
                sleepEnd: end,
                progressStart: isPlaying ? now.addingTimeInterval(-elapsed / speed) : nil,
                progressEnd: isPlaying ? now.addingTimeInterval(left / speed) : nil,
                fraction: min(1, max(0, elapsed / max(1, chapterEnd - chapterStart)))
            )
        )
    }

    func stop() {
        syncProgress(state: "stopped")
        generation += 1
        startRequest += 1
        isLoading = false
        watchdog?.cancel()
        wantsPlay = false
        needsReload = false
        atEnd = false
        resumeAfterInterruption = false
        pausedAt = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        book = nil
        tracks = []
        chapters = []
        isPlaying = false
        position = 0
        setSleepTimer(nil)
        if isActive { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }     // leave it alone while music is playing
    }

    // MARK: - Periodic work

    private func tick() {
        guard let item = player.currentItem, tracks.indices.contains(currentTrackIndex) else { return }
        // The stream broke off and is being reopened: its clock can't be trusted.
        guard item.status != .failed else { checkSleepTimer(); return }
        let status = player.timeControlStatus
        let buffering = status == .waitingToPlayAtSpecifiedRate
        if isBuffering != buffering { isBuffering = buffering }
        if seekPending {
            // Arrived (or, as a safety net, the seek never reported back): trust the player's time again.
            let arrived = abs(tracks[currentTrackIndex].start + player.currentTime().seconds - position) < 3
            guard status == .playing, arrived || Date().timeIntervalSince(seekStarted) > 5 else {
                checkSleepTimer()
                return
            }
            seekPending = false
        }
        let previousPosition = position
        let local = player.currentTime().seconds
        if local.isFinite {
            let now = tracks[currentTrackIndex].start + max(0, local)
            if now != position { position = now }
        }
        if status == .playing { itemStarted = true }
        let moved = position - previousPosition
        if isPlaying, !buffering, moved > 0, moved < 3 { stats?.add(moved, bookKey: progressKey, position: position) }
        checkSleepTimer()
        if isPlaying, Date().timeIntervalSince(lastSync) > 15 { syncProgress(state: "playing") }
        if let index = currentChapterIndex, index != nowPlayingChapter {
            nowPlayingChapter = index
            updateNowPlaying()
        }
    }

    private func checkSleepTimer() {
        guard isPlaying else { return }
        if let sleepDeadline {
            let left = sleepDeadline.timeIntervalSinceNow
            if left <= 0 {
                pause()
                setSleepTimer(nil)
            } else if left < 10 {
                player.volume = Float(left / 10)
            }
        } else if let sleepChapterEnd, position >= sleepChapterEnd - 0.4 {
            pause()
            setSleepTimer(nil)
        }
    }

    private func trackDidEnd() {
        guard tracks.indices.contains(currentTrackIndex) else { return }
        let finished = tracks[currentTrackIndex]
        if let server { Task { try? await server.scrobble(finished.id) } }
        if currentTrackIndex + 1 < tracks.count {
            position = tracks[currentTrackIndex + 1].start
            loadItem(at: currentTrackIndex + 1, localTime: 0, autoplay: true)
        } else {
            isPlaying = false
            wantsPlay = false
            atEnd = true
            position = duration
            stats?.flush()
            if sleepMode != nil { setSleepTimer(nil) }
            progressStore?.update(progressKey, position: duration, duration: duration, finished: true)
            updateNowPlaying()
        }
    }

    private func syncProgress(state: String) {
        guard book != nil, tracks.indices.contains(currentTrackIndex) else { return }
        lastSync = Date()
        stats?.flush()
        progressStore?.update(progressKey, position: position, duration: duration, finished: atEnd)
        guard let server else { return }
        let track = tracks[currentTrackIndex]
        let local = max(0, position - track.start)
        Task { try? await server.timeline(ratingKey: track.id, state: state, time: local, duration: track.duration) }
    }

    private func trackIndex(for time: TimeInterval) -> Int {
        tracks.lastIndex { $0.start <= time } ?? 0
    }

    // MARK: - System integration

    private func updateNowPlaying() {
        guard isActive else { return }
        guard let book else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            activities.end()
            return
        }
        defer { refreshLiveActivity() }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: book.title,
            MPMediaItemPropertyArtist: book.author,
            MPMediaItemPropertyAlbumTitle: currentChapter?.title ?? book.title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let index = currentChapterIndex {
            info[MPNowPlayingInfoPropertyChapterNumber] = index
            info[MPNowPlayingInfoPropertyChapterCount] = chapters.count
        }
        if let image = artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func refreshRemoteSkipIntervals() {
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: Self.skipBackInterval)]
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: Self.skipForwardInterval)]
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        refreshRemoteSkipIntervals()

        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { if self?.isActive == true { self?.play() } }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { if self?.isActive == true { self?.pause() } }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { if self?.isActive == true { self?.togglePlayPause() } }
            return .success
        }
        center.skipBackwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
            MainActor.assumeIsolated { if self?.isActive == true { self?.skip(by: -interval) } }
            return .success
        }
        center.skipForwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 30
            MainActor.assumeIsolated { if self?.isActive == true { self?.skip(by: interval) } }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let time = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            MainActor.assumeIsolated { if self?.isActive == true { self?.seek(to: time) } }
            return .success
        }
        center.changePlaybackRateCommand.supportedPlaybackRates = [0.75, 1, 1.25, 1.5, 1.75, 2].map { NSNumber(value: $0) }
        center.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let newRate = (event as? MPChangePlaybackRateCommandEvent)?.playbackRate else { return .commandFailed }
            MainActor.assumeIsolated { if self?.isActive == true { self?.setRate(newRate) } }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { if self?.isActive == true { self?.nextChapter() } }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { if self?.isActive == true { self?.previousChapter() } }
            return .success
        }
    }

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
                    // Only pick up again if it was playing when the call or alarm came in.
                    if options?.contains(.shouldResume) == true, self.isActive, self.resumeAfterInterruption { self.play() }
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
}
