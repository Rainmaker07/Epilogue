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
    /// The book played to its end by itself (not stopped by the sleep timer).
    /// Returns true when another book follows.
    @ObservationIgnored var onBookEnded: ((Book) -> Bool)?
    @ObservationIgnored var onPaused: (() -> Void)?
    /// Most of the book has been heard: time to get the next one ready.
    @ObservationIgnored var onNearEnd: ((Book) -> Void)?
    /// Where you were before a jump, offered for a short while as a way back.
    private(set) var jumpOrigin: TimeInterval?
    /// True when this book has a speed of its own.
    private(set) var hasOwnRate = false
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    // Recovery after a stream fails.
    @ObservationIgnored private var skipMimeHint = false
    @ObservationIgnored private var itemStarted = false
    @ObservationIgnored private var needsReload = false
    @ObservationIgnored private var failureCount = 0
    @ObservationIgnored private var lastFailure = Date.distantPast
    @ObservationIgnored private weak var lastFailedItem: AVPlayerItem?
    // While a seek is under way the player still reports the old time (or 0), so `position` keeps the target.
    @ObservationIgnored private var seekState = SeekState()
    /// Whether playback should begin once the current file is ready.
    @ObservationIgnored private var wantsPlay = false
    /// The book played to its very end.
    @ObservationIgnored private var atEnd = false
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var startRequest = 0
    @ObservationIgnored private var watchdog: Task<Void, Never>?

    private let player = AVQueuePlayer()
    /// The file being played. The queue player drops an item by itself when it ends or fails, so this is kept separately.
    @ObservationIgnored private var loaded: AVPlayerItem?
    /// The next file, opened ahead of time so it follows without a pause.
    @ObservationIgnored private var upcoming: (index: Int, item: AVPlayerItem)?
    @ObservationIgnored private var localFile: ((String) -> URL?)?
    @ObservationIgnored private var reports: PlexReports?
    @ObservationIgnored private let audioEvents = AudioSessionEvents()
    @ObservationIgnored private var jumpClear: Task<Void, Never>?
    @ObservationIgnored private var nearEndReported = false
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

    /// Off: the headphones' next and previous buttons skip seconds. On: they jump a whole chapter.
    static var headphonesSkipChapters: Bool { UserDefaults.standard.bool(forKey: "player.headphoneChapters") }

    /// Whether the lock screen's bar covers the chapter (default) or the whole book.
    static var lockScreenShowsChapter: Bool {
        UserDefaults.standard.object(forKey: "player.lockScreenChapter") as? Bool ?? true
    }

    private static let bookRatesKey = "player.bookRates"
    private static var bookRates: [String: Double] {
        get { UserDefaults.standard.dictionary(forKey: bookRatesKey) as? [String: Double] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: bookRatesKey) }
    }

    /// The speed of every book that has none of its own.
    static var generalRate: Float {
        let saved = UserDefaults.standard.double(forKey: "player.rate")
        return saved > 0 ? Float(saved) : 1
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
        rate = Self.generalRate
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

    /// `keepingSleepTimer`: the next book of a series carries on with the timer that was running.
    func start(_ book: Book, model: AppModel, from startOverride: TimeInterval? = nil, keepingSleepTimer: Bool = false) async {
        startRequest += 1
        let request = startRequest
        if self.book?.id == book.id {
            isLoading = false
            // Already open: jumping to a chapter or bookmark needs no new lookup, and keeps the sleep timer.
            if let startOverride { seek(to: startOverride, play: true) } else if !isPlaying { play() }
            return
        }
        guard let server = model.server else { return }
        if model.isFinished(book), let played = model.lastPlayed(book) {
            model.progress.keepFinishDate(model.key(book.id), played)
        }
        isLoading = true
        defer { if request == startRequest { isLoading = false } }
        do {
            let raw = try await model.tracksForPlayback(of: book)
            // Another book was chosen while this one's files were being looked up.
            guard request == startRequest else { return }
            guard !raw.isEmpty else {
                onError?("This book has no playable files.")
                return
            }
            let start = startOverride ?? model.resumePosition(for: book, tracks: raw)
            let timer = keepingSleepTimer ? sleepDeadline : nil
            load(
                book: book, tracks: raw, server: server, startAt: start,
                progressStore: model.progress, stats: model.stats, reports: model.reports, progressKey: model.key(book.id),
                coverURL: model.imageURL(book.thumb, size: 1024),
                localFile: { [downloads = model.downloads, key = model.key(book.id)] trackID in
                    downloads.localURL(bookKey: key, trackID: trackID)
                }
            )
            if let timer, timer > Date() {
                setSleepTimer(.minutes(sleepMinutes))
                sleepDeadline = timer
                refreshLiveActivity()
            }
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }

    private func load(
        book: Book, tracks raw: [PlexMetadata], server: PlexServer, startAt: TimeInterval,
        progressStore: ProgressStore, stats: StatsStore, reports: PlexReports, progressKey: String, coverURL: URL?,
        localFile: @escaping (String) -> URL?
    ) {
        var list: [PlayableTrack] = []
        var offset: TimeInterval = 0
        for track in raw {
            guard let part = track.part else { continue }
            list.append(PlayableTrack(
                id: track.ratingKey,
                title: track.title.nonEmpty ?? "Part \(list.count + 1)",
                url: server.streamURL(partKey: part.key),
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
        self.reports = reports
        self.localFile = localFile
        self.progressKey = progressKey
        jumpOrigin = nil
        nearEndReported = false
        let own = Self.bookRates[progressKey]
        hasOwnRate = own != nil
        rate = own.map { Float($0) } ?? Self.generalRate
        player.defaultRate = rate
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
            guard let key = track.partKey else { return track }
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
        let text = parts.joined(separator: " · ")
        return PlexRelay.isRelay(PlexStreamLoader.realURL(of: item.asset)) ? "\(PlexRelay.notice)\n\n\(text)" : text
    }

    private func itemFailed(_ item: AVPlayerItem, index: Int) {
        guard loaded === item, lastFailedItem !== item, tracks.indices.contains(index) else { return }
        lastFailedItem = item
        if Date().timeIntervalSince(lastFailure) > 60 { failureCount = 0 }
        lastFailure = Date()
        failureCount += 1
        dropUpcoming()
        player.pause()
        // A wrong file-type hint can make a good file fail right away: retry with AVPlayer working it out.
        // A connection that drops mid-book just needs reopening at the current spot.
        if failureCount <= 2 {
            if !itemStarted { skipMimeHint.toggle() }
            let isLocal = source(of: tracks[index]).isFileURL
            let token = generation
            Task {
                // The server may have another address by now.
                if !isLocal { await self.reconnect?() }
                // Something else was opened, or this was reopened by hand in the meantime.
                guard token == self.generation, self.loaded === item, self.tracks.indices.contains(index) else { return }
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

    /// The downloaded copy if it is (still) there, otherwise the server. Asked anew for every file,
    /// so a download can finish or be removed while the book plays.
    private func source(of track: PlayableTrack) -> URL { localFile?(track.id) ?? track.url }

    private func makeItem(for track: PlayableTrack, mime: String?) -> AVPlayerItem {
        let item = AVPlayerItem(asset: PlexStreamLoader.makeAsset(url: source(of: track), mime: mime))
        // Speeding through pauses changes the speed all the time; this one handles that best for speech.
        item.audioTimePitchAlgorithm = VoiceTap.skipsSilence ? .timeDomain : .spectral
        attachVoice(to: item)
        return item
    }

    private func attachVoice(to item: AVPlayerItem) {
        guard VoiceTap.boost || VoiceTap.skipsSilence else { return }
        Task {
            await VoiceTap.attach(to: item) { [weak self, weak item] silent in
                MainActor.assumeIsolated {
                    guard let self, let item else { return }
                    self.silenceChanged(silent, in: item)
                }
            }
        }
    }

    /// Hurries through a pause and returns to normal as soon as the reading continues.
    private func silenceChanged(_ silent: Bool, in item: AVPlayerItem) {
        guard item === loaded, isPlaying, player.timeControlStatus == .playing else { return }
        player.rate = silent && VoiceTap.skipsSilence ? max(rate * 2, 3) : rate
    }

    /// Voice boost or skipping silences was switched on or off.
    func voiceSettingsChanged() {
        dropUpcoming()
        guard let loaded else { return }
        loaded.audioMix = nil
        if isPlaying { player.rate = rate }
        attachVoice(to: loaded)
    }

    private func dropUpcoming() {
        if let upcoming { player.remove(upcoming.item) }
        upcoming = nil
    }

    /// Opens the next file shortly before this one ends, so there's no pause between them.
    private func prepareUpcoming() {
        let next = currentTrackIndex + 1
        guard upcoming == nil, isPlaying, let loaded, tracks.indices.contains(next),
              tracks[currentTrackIndex].end - position < 40 * Double(max(1, rate)),
              tracks[currentTrackIndex].end - position > 1,
              // The sleep timer stops at the end of this file.
              (sleepChapterEnd ?? .infinity) > tracks[currentTrackIndex].end + 0.5 else { return }
        let item = makeItem(for: tracks[next], mime: tracks[next].mimeType)
        guard player.canInsert(item, after: loaded) else { return }
        player.insert(item, after: loaded)
        upcoming = (next, item)
    }

    /// Watches a file for its end and for failures.
    private func observe(_ item: AVPlayerItem, index: Int) {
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
    }

    private func loadItem(at index: Int, localTime: TimeInterval, autoplay: Bool) {
        guard tracks.indices.contains(index) else { return }
        wantsPlay = autoplay
        needsReload = false
        itemStarted = false
        let seek = seekState.begin()
        player.pause()
        let track = tracks[index]
        let item = makeItem(for: track, mime: skipMimeHint ? nil : track.mimeType)
        let url = source(of: track)
        watchdog?.cancel()
        if autoplay, !url.isFileURL {
            watchdog = Task { [weak self, player] in
                let problem = await StreamWatchdog.watch(player, item: item, url: url) { [weak self] in
                    self?.loaded === item && self?.wantsPlay == true
                }
                guard let self, let problem else { return }
                self.isBuffering = false
                self.onError?(problem)
            }
        }
        observe(item, index: index)
        upcoming = nil
        player.removeAllItems()
        player.insert(item, after: nil)
        loaded = item
        currentTrackIndex = index
        isBuffering = true
        let token = generation
        Task {
            if localTime > 0.5 {
                let finished = await self.player.seek(
                    to: CMTime(seconds: localTime, preferredTimescale: 1000),
                    toleranceBefore: .zero, toleranceAfter: .zero
                )
                if finished { self.seekState.end(seek) }
            } else {
                self.seekState.end(seek)
            }
            // Paused, stopped or moved on while this file was opening: don't start it.
            guard token == self.generation, self.loaded === item, self.wantsPlay else { return }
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
        let found = await Self.chapters(trackID: trackID, server: server, url: source(of: track), mime: track.mimeType, partKey: track.partKey)
        guard token == generation, found.count > 1 else { return }
        chapters = found.clamped(to: duration)
        if sleepMode == .endOfChapter { sleepChapterEnd = currentChapter?.end }
        updateNowPlaying()
    }

    private final class ChapterBox { let list: [Chapter]; init(_ list: [Chapter]) { self.list = list } }
    nonisolated private static let chapterCache = NSCache<NSString, ChapterBox>()

    /// Chapters of a single-file book. Titles come from the file itself first, then Plex's list, then AVFoundation.
    nonisolated static func chapters(trackID: String, server: PlexServer?, url: URL, mime: String?, partKey: String?, reread: Bool = false) async -> [Chapter] {
        // The part's address changes when the file on the server is replaced.
        let saved = [server?.machineIdentifier ?? "", trackID, partKey ?? ""].joined(separator: "-")
        if !reread {
            if let hit = chapterCache.object(forKey: saved as NSString) { return hit.list }
            if let kept = ChapterCache.load(saved), kept.count > 1 {
                chapterCache.setObject(ChapterBox(kept), forKey: saved as NSString)
                return kept
            }
        }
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
        if found.count > 1 {
            chapterCache.setObject(ChapterBox(found), forKey: saved as NSString)
            ChapterCache.save(found, saved)
        }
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
            seek(to: 0, play: true, isJump: false)
            return
        }
        if needsReload || loaded == nil || loaded?.status == .failed {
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
                seek(to: position - rewind, play: true, isJump: false)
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
        onPaused?()
    }

    func togglePlayPause() {
        isPlaying ? pause() : play()
    }

    /// Remembers the place before a jump. Several skips in a row count as one.
    private func rememberJump(from origin: TimeInterval, to target: TimeInterval) {
        let start = jumpOrigin ?? origin
        jumpOrigin = abs(target - start) > 20 ? start : nil
        jumpClear?.cancel()
        jumpClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { self?.jumpOrigin = nil }
        }
    }

    /// Goes back to where you were before the last jump.
    func undoJump() {
        guard let origin = jumpOrigin else { return }
        jumpClear?.cancel()
        jumpOrigin = nil
        seek(to: origin, isJump: false)
    }

    /// The same book was listened to on the watch meanwhile: carry on from there next time.
    func moveSilently(to target: TimeInterval) {
        guard !isPlaying, !tracks.isEmpty else { return }
        pausedAt = nil
        atEnd = false
        seek(to: target, play: false, isJump: false)
    }

    func seek(to target: TimeInterval, play shouldPlay: Bool? = nil, isJump: Bool = true) {
        guard !tracks.isEmpty else { return }
        if isJump, !atEnd { rememberJump(from: position, to: min(max(0, target), duration)) }
        let playAfter = shouldPlay ?? isPlaying
        let clamped = min(max(0, target), max(0, duration - 0.5))
        let index = trackIndex(for: clamped)
        let local = clamped - tracks[index].start
        atEnd = false
        position = clamped
        if index != currentTrackIndex || loaded == nil || needsReload || loaded?.status == .failed {
            // A book that is still opening counts as playing.
            loadItem(at: index, localTime: local, autoplay: shouldPlay ?? (isPlaying || wantsPlay))
        } else {
            if local < tracks[index].duration - 60 { dropUpcoming() }
            let token = seekState.begin()
            player.seek(
                to: CMTime(seconds: local, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero
            ) { [weak self] finished in
                guard finished else { return }
                Task { @MainActor in self?.seekState.end(token) }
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
        if hasOwnRate { Self.bookRates[progressKey] = Double(newRate) }
        else { UserDefaults.standard.set(Double(newRate), forKey: "player.rate") }
        player.defaultRate = newRate
        if isPlaying { player.rate = newRate }
        updateNowPlaying()
    }

    /// Gives this book a speed of its own, or lets it follow the general speed again.
    func setOwnRate(_ own: Bool) {
        guard book != nil, own != hasOwnRate else { return }
        hasOwnRate = own
        if own {
            Self.bookRates[progressKey] = Double(rate)
        } else {
            Self.bookRates[progressKey] = nil
            setRate(Self.generalRate)
        }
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
        upcoming = nil
        player.removeAllItems()
        loaded = nil
        jumpOrigin = nil
        jumpClear?.cancel()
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
        // The queue may have moved on a moment before this hears about it.
        guard let item = loaded, player.currentItem === item || item.status == .failed, tracks.indices.contains(currentTrackIndex) else { return }
        // The stream broke off and is being reopened: its clock can't be trusted.
        guard item.status != .failed else { checkSleepTimer(); return }
        let status = player.timeControlStatus
        let buffering = status == .waitingToPlayAtSpecifiedRate
        if isBuffering != buffering { isBuffering = buffering }
        let previousPosition = position
        let local = player.currentTime().seconds
        guard seekState.isSettled(
            playerTime: tracks[currentTrackIndex].start + local, target: position, isPlaying: status == .playing
        ) else {
            checkSleepTimer()
            return
        }
        if local.isFinite {
            let now = tracks[currentTrackIndex].start + max(0, local)
            if now != position { position = now }
        }
        if status == .playing { itemStarted = true }
        let moved = position - previousPosition
        if isPlaying, !buffering, moved > 0, moved < 3 { stats?.add(moved, bookKey: progressKey, position: position) }
        checkSleepTimer()
        prepareUpcoming()
        if isPlaying, Date().timeIntervalSince(lastSync) > 15 { syncProgress(state: "playing") }
        if !nearEndReported, isPlaying, let book, duration > 0, position / duration > 0.8 {
            nearEndReported = true
            onNearEnd?(book)
        }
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
        if let server, let book {
            reports?.add(PlexReport(kind: .finished, machine: server.machineIdentifier, id: finished.id, book: book.id))
        }
        if currentTrackIndex + 1 < tracks.count {
            let next = currentTrackIndex + 1
            let sleeps = sleepMode == .endOfChapter && (sleepChapterEnd ?? .infinity) <= finished.end + 0.5
            if let ready = upcoming, ready.index == next, ready.item.status != .failed {
                // Already playing: the queue moved on by itself.
                upcoming = nil
                loaded = ready.item
                currentTrackIndex = next
                position = tracks[next].start
                seekState.reset()
                itemStarted = false
                skipMimeHint = false
                observe(ready.item, index: next)
                if sleeps { pause() } else if player.rate != rate { player.rate = rate }
                updateNowPlaying()
            } else {
                position = tracks[next].start
                loadItem(at: next, localTime: 0, autoplay: !sleeps)
                if sleeps { pause() }
            }
            if sleeps { setSleepTimer(nil) }
        } else {
            loaded = nil
            let stoppedBySleep = sleepMode == .endOfChapter
            isPlaying = false
            wantsPlay = false
            atEnd = true
            position = duration
            stats?.flush()
            progressStore?.update(progressKey, position: duration, duration: duration, finished: true)
            // The next book of a series carries on with a minutes timer; it takes it over when it starts.
            let continues = !stoppedBySleep && book.map { onBookEnded?($0) ?? false } == true
            if !continues { setSleepTimer(nil) }
            updateNowPlaying()
        }
    }

    private func syncProgress(state: String) {
        guard book != nil, tracks.indices.contains(currentTrackIndex) else { return }
        lastSync = Date()
        stats?.flush()
        progressStore?.update(progressKey, position: position, duration: duration, finished: atEnd)
        guard let server, let reports, let book else { return }
        let track = tracks[currentTrackIndex]
        let local = max(0, position - track.start)
        reports.add(PlexReport(
            kind: .progress, machine: server.machineIdentifier, id: track.id, book: book.id,
            state: state, time: local, duration: track.duration
        ))
        // Pauses that were skipped put the lock screen's own clock behind.
        if isPlaying, VoiceTap.skipsSilence { updateNowPlaying() }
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
        // The bar covers the chapter, so it can be used to find a spot; or the whole book, if chosen in Settings.
        let chapter = Self.lockScreenShowsChapter && chapters.count > 1 ? currentChapter : nil
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: book.title,
            MPMediaItemPropertyArtist: book.author,
            MPMediaItemPropertyAlbumTitle: currentChapter?.title ?? book.title,
            MPMediaItemPropertyPlaybackDuration: chapter?.duration ?? duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, position - (chapter?.start ?? 0)),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if chapter == nil, let index = currentChapterIndex {
            info[MPNowPlayingInfoPropertyChapterNumber] = index
            info[MPNowPlayingInfoPropertyChapterCount] = chapters.count
        }
        if let image = artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// A lock screen setting was changed.
    func lockScreenSettingChanged() { updateNowPlaying() }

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
            MainActor.assumeIsolated {
                guard let self, self.isActive else { return }
                let chapter = Self.lockScreenShowsChapter && self.chapters.count > 1 ? self.currentChapter : nil
                self.seek(to: (chapter?.start ?? 0) + time)
            }
            return .success
        }
        center.changePlaybackRateCommand.supportedPlaybackRates = [0.75, 1, 1.25, 1.5, 1.75, 2].map { NSNumber(value: $0) }
        center.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let newRate = (event as? MPChangePlaybackRateCommandEvent)?.playbackRate else { return .commandFailed }
            MainActor.assumeIsolated { if self?.isActive == true { self?.setRate(newRate) } }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActive else { return }
                if Self.headphonesSkipChapters { self.nextChapter() } else { self.skipForward() }
            }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActive else { return }
                if Self.headphonesSkipChapters { self.previousChapter() } else { self.skipBackward() }
            }
            return .success
        }
    }

    private func observeAudioSession() {
        audioEvents.onInterrupted = { [weak self] in
            guard let self, self.isPlaying else { return }
            self.pause()
            self.resumeAfterInterruption = true
        }
        audioEvents.onInterruptionEnded = { [weak self] mayResume in
            guard let self else { return }
            // Only pick up again if it was playing when the call or alarm came in.
            if mayResume, self.isActive, self.resumeAfterInterruption { self.play() }
            self.resumeAfterInterruption = false
        }
        audioEvents.onHeadphonesRemoved = { [weak self] in
            if self?.isPlaying == true { self?.pause() }
        }
    }
}
