import AVFoundation
import MediaPlayer
import Observation
import SwiftUI
import UIKit

/// Plays music from Plex: a reorderable queue, shuffle and repeat, gapless playback (or crossfade),
/// volume leveling, an optional equalizer, lyrics, and Last.fm / Plex scrobbling.
@MainActor @Observable
final class MusicEngine {
    private(set) var queue: [QueueEntry] = []
    private(set) var index = 0
    private(set) var position: TimeInterval = 0
    private(set) var isPlaying = false {
        didSet {
            guard isPlaying != oldValue else { return }
            if !isPlaying, isBuffering { isBuffering = false }
            updateTimer()
        }
    }
    private(set) var isBuffering = false
    /// When the sleep timer will pause, while one is running.
    private(set) var sleepDeadline: Date?
    private(set) var shuffle: Bool
    private(set) var repeatMode: RepeatMode
    private(set) var lyrics: Lyrics?
    private(set) var artwork: UIImage?
    /// True while music owns the lock screen controls (the audiobook player is the other owner).
    private(set) var isActive = false
    @ObservationIgnored var onActivate: (() -> Void)?

    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private let players = [AVQueuePlayer(), AVQueuePlayer()]
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var active = 0
    @ObservationIgnored private var currentItem: AVPlayerItem?
    @ObservationIgnored private var nextItem: AVPlayerItem?
    @ObservationIgnored private var nextIndex: Int?
    @ObservationIgnored private var nextOnIdle = false
    @ObservationIgnored private var original: [QueueEntry] = []
    @ObservationIgnored private var fading = false
    @ObservationIgnored private var fadeTarget: (index: Int, item: AVPlayerItem)?
    @ObservationIgnored private var fadeTimer: Timer?
    @ObservationIgnored private var tickTimer: Timer?
    @ObservationIgnored private var listened: TimeInterval = 0
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var generation = 0
    private final class WeakItem { weak var item: AVPlayerItem?; init(_ item: AVPlayerItem) { self.item = item } }
    @ObservationIgnored private var statusObservers: [(item: WeakItem, token: NSKeyValueObservation)] = []
    @ObservationIgnored private var retriedTrackID: String?
    /// The song whose stream broke off, while the connection is being looked up again.
    @ObservationIgnored private weak var recoveringItem: AVPlayerItem?
    @ObservationIgnored private var failuresInARow = 0
    /// Seconds played since the song was last opened; a while without trouble means the connection is fine again.
    @ObservationIgnored private var playedSinceLoad: TimeInterval = 0
    @ObservationIgnored private var artworkThumb: String?
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var seekState = SeekState()
    @ObservationIgnored private let audioEvents = AudioSessionEvents()
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var queueUpdated: Date?
    @ObservationIgnored private var restoring = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var syncCounter = 0.0
    /// Called (debounced) when the queue changes, so it can be synced to other devices.
    @ObservationIgnored var onQueueChange: (() -> Void)?

    static var crossfadeSeconds: Double { UserDefaults.standard.double(forKey: "music.crossfade") }
    static var levelingEnabled: Bool { UserDefaults.standard.object(forKey: "music.leveling") as? Bool ?? true }

    init(model: AppModel) {
        self.model = model
        shuffle = UserDefaults.standard.bool(forKey: "music.shuffle")
        repeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: "music.repeat") ?? "") ?? .off
        configureRemoteCommands()
        observeNotifications()
        EQSettings.shared.onNeedsTap = { [weak self] in self?.attachEqualizer() }
        if let saved = AppFiles.load(MusicQueueSnapshot.self, from: Self.queueFile) { restore(saved) }
    }

    /// Only runs while there is something to follow.
    private func updateTimer() {
        tickTimer?.invalidate()
        tickTimer = nil
        guard isPlaying else { return }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tickTimer?.tolerance = 0.1
    }

    // MARK: - Derived state

    private var player: AVQueuePlayer { players[active] }
    private var idle: AVQueuePlayer { players[1 - active] }
    var current: MusicTrack? { queue.indices.contains(index) ? queue[index].track : nil }
    var duration: TimeInterval { current?.duration ?? 0 }
    var upNext: [QueueEntry] { index + 1 < queue.count ? Array(queue[(index + 1)...]) : [] }
    var history: [QueueEntry] { index > 0 ? Array(queue[..<index]) : [] }

    // MARK: - Starting playback

    /// Replaces the queue. With shuffle on, the chosen song plays first and the rest is shuffled.
    func play(_ tracks: [MusicTrack], startAt: Int = 0, shuffled: Bool? = nil) {
        guard tracks.indices.contains(startAt) else { return }
        if let shuffled { setShuffle(shuffled, reorder: false) }
        var entries = tracks.map { QueueEntry(track: $0) }
        original = entries
        var start = startAt
        if shuffle {
            let first = entries.remove(at: start)
            entries.shuffle()
            entries.insert(first, at: 0)
            start = 0
        }
        queue = entries
        load(at: start, autoplay: true)
    }

    func playNext(_ tracks: [MusicTrack]) {
        guard !tracks.isEmpty else { return }
        if queue.isEmpty { play(tracks); return }
        settleFade()
        let entries = tracks.map { QueueEntry(track: $0) }
        // In the unshuffled list too they follow this song, so turning shuffle off leaves them next.
        let here = queue.indices.contains(index) ? original.firstIndex { $0.id == queue[index].id } : nil
        original.insert(contentsOf: entries, at: here.map { $0 + 1 } ?? original.count)
        queue.insert(contentsOf: entries, at: index + 1)
        prepareNext()
    }

    func addToQueue(_ tracks: [MusicTrack]) {
        guard !tracks.isEmpty else { return }
        if queue.isEmpty { play(tracks); return }
        let entries = tracks.map { QueueEntry(track: $0) }
        queue.append(contentsOf: entries)
        original.append(contentsOf: entries)
        // The song after this one is unchanged, so keep what's already loaded for it.
        if fading || (nextItem != nil && nextIndex == index + 1) { queueChanged() } else { prepareNext() }
    }

    func removeUpNext(at offsets: IndexSet) {
        let upcoming = upNext
        var removed = Set(offsets.filter { upcoming.indices.contains($0) }.map { upcoming[$0].id })
        settleFade()    // may move on to the next song, so the songs were looked up first
        guard queue.indices.contains(index) else { return }
        let currentID = queue[index].id
        removed.remove(currentID)
        queue.removeAll { removed.contains($0.id) }
        original.removeAll { removed.contains($0.id) }
        index = queue.firstIndex { $0.id == currentID } ?? 0
        prepareNext()
    }

    func moveUpNext(from source: IndexSet, to destination: Int) {
        var upcoming = upNext
        upcoming.move(fromOffsets: source, toOffset: destination)
        settleFade()
        guard queue.indices.contains(index) else { return }
        let played = Array(queue[...index])
        let done = Set(played.map(\.id))
        queue = played + upcoming.filter { !done.contains($0.id) }
        prepareNext()
    }

    func clearUpNext() {
        settleFade()
        guard queue.indices.contains(index) else { return }
        queue = Array(queue[...index])
        original = queue
        prepareNext()
    }

    func jump(to queueIndex: Int) {
        guard queue.indices.contains(queueIndex) else { return }
        load(at: queueIndex, autoplay: true)
    }

    func stop() {
        pause(after: 0)
        finishCurrentTrack()
        cancelFade()
        generation += 1
        players.forEach { $0.pause(); $0.removeAllItems() }
        queue = []
        original = []
        currentItem = nil
        nextItem = nil
        nextIndex = nil
        isPlaying = false
        isBuffering = false
        seekState.reset()
        resumeAfterInterruption = false
        watchdog?.cancel()
        position = 0
        lyrics = nil
        artwork = nil
        artworkThumb = nil
        if isActive { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
        queueChanged()
    }

    // MARK: - Transport

    func play() {
        guard current != nil else { return }
        resumeAfterInterruption = false
        if currentItem == nil || currentItem?.status == .failed {
            // A queue restored from this or another device, or a song that failed: start it from the saved spot.
            load(at: index, autoplay: true, startAt: position)
            return
        }
        activate()
        player.play()
        if fading { idle.play() }
        isPlaying = true
        updateNowPlaying()
    }

    /// The sleep timer, from the player, Siri or Shortcuts. 0 turns it off.
    func pause(after minutes: Int) {
        sleepTask?.cancel()
        sleepDeadline = nil
        guard minutes > 0 else { return }
        sleepDeadline = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled else { return }
            self?.sleepDeadline = nil
            self?.pause()
        }
    }

    func pause() {
        settleFade()
        players.forEach { $0.pause() }
        isPlaying = false
        resumeAfterInterruption = false
        updateNowPlaying()
        model.stats.flush()
        queueChanged()
    }

    func togglePlayPause() { isPlaying ? pause() : play() }

    func next() {
        guard !queue.isEmpty else { return }
        if index + 1 < queue.count {
            load(at: index + 1, autoplay: true)
        } else if repeatMode == .all {
            load(at: 0, autoplay: true)
        } else {
            load(at: index, autoplay: false)
        }
    }

    func previous() {
        if position > 3 || index == 0 {
            seek(to: 0)
        } else {
            load(at: index - 1, autoplay: true)
        }
    }

    func seek(to time: TimeInterval) {
        settleFade()
        let target = min(max(0, time), max(0, duration - 0.3))
        position = target
        if currentItem != nil { seekPlayer(to: target) }
        updateNowPlaying()
    }

    private func seekPlayer(to target: TimeInterval) {
        let token = seekState.begin()
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero
        ) { [weak self] finished in
            guard finished else { return }
            Task { @MainActor in self?.seekState.end(token) }
        }
    }

    /// Re-prepares the next song after a playback setting (such as crossfade) changes.
    func settingsChanged() { prepareNext() }

    /// The server has another address: the song waiting to play next was still pointed at the old one.
    func serverMoved() { if nextItem != nil { prepareNext() } }

    func toggleShuffle() { setShuffle(!shuffle, reorder: true) }

    func cycleRepeat() {
        repeatMode = repeatMode.next
        UserDefaults.standard.set(repeatMode.rawValue, forKey: "music.repeat")
        prepareNext()
    }

    private func setShuffle(_ value: Bool, reorder: Bool) {
        guard value != shuffle else { return }
        shuffle = value
        UserDefaults.standard.set(value, forKey: "music.shuffle")
        guard reorder else { return }
        settleFade()
        guard let currentEntry = queue.indices.contains(index) ? queue[index] : nil else { return }
        if value {
            original = queue
            var rest = Array(queue[(index + 1)...])
            rest.shuffle()
            queue = Array(queue[...index]) + rest
        } else {
            let known = Set(queue.map(\.id))
            let restored = original.filter { known.contains($0.id) }
            queue = restored
            index = restored.firstIndex { $0.id == currentEntry.id } ?? 0
        }
        prepareNext()
    }

    // MARK: - Loading and gapless / crossfade

    private func load(at newIndex: Int, autoplay: Bool, startAt: TimeInterval = 0) {
        guard queue.indices.contains(newIndex) else { return }
        finishCurrentTrack()
        cancelFade()
        generation += 1
        players.forEach { $0.pause(); $0.removeAllItems() }
        index = newIndex
        currentItem = nil
        nextItem = nil
        nextIndex = nil
        seekState.reset()
        playedSinceLoad = 0
        position = max(0, startAt)
        watchdog?.cancel()
        guard let track = current, let item = makeItem(for: track) else {
            model.errorMessage = "Couldn't play this song. Check your Plex connection."
            isPlaying = false
            isBuffering = false
            updateNowPlaying()
            return
        }
        currentItem = item
        player.volume = volume(for: track)
        player.insert(item, after: nil)
        if startAt > 1 { seekPlayer(to: startAt) }
        listened = 0
        startedAt = Date()
        // Let this song get going before the next one starts loading, so the server isn't hit with two requests at once.
        let loadGeneration = generation
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, self.generation == loadGeneration else { return }
            self.prepareNext()
        }
        queueChanged()
        activate()
        if autoplay { player.play() }
        isPlaying = autoplay
        trackDidStart(track)
        if autoplay, let streamURL = PlexStreamLoader.realURL(of: item.asset), !streamURL.isFileURL {
            watchdog = Task { [weak self, player] in
                let problem = await StreamWatchdog.watch(player, item: item, url: streamURL) { [weak self] in
                    self?.currentItem === item && self?.isPlaying == true
                }
                if let self, let problem { self.model.errorMessage = problem }
            }
        }
    }

    private func makeItem(for track: MusicTrack) -> AVPlayerItem? {
        let url: URL
        if let local = model.downloads.localURL(forTrack: track.id) {
            url = local
        } else if let key = track.partKey, let server = model.server {
            url = server.streamURL(partKey: key)
        } else {
            return nil
        }
        let item = AVPlayerItem(asset: PlexStreamLoader.makeAsset(
            url: url, mime: PlayerEngine.mimeType(container: track.container, file: track.file)
        ))
        statusObservers.removeAll { $0.item.item == nil }
        statusObservers.append((WeakItem(item), item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let detail = PlayerEngine.describe(item)
            Task { @MainActor in self?.itemDidFail(item, detail: detail) }
        }))
        if EQSettings.shared.enabled || EQMeter.shared.isListening {
            Task { await EQTap.attach(to: item) }
        }
        return item
    }

    /// The equalizer was switched on, or a song is to be measured: add it to what's already open.
    private func attachEqualizer() {
        for item in [currentItem, nextItem].compactMap({ $0 }) where item.audioMix == nil {
            Task { await EQTap.attach(to: item) }
        }
    }

    /// The equalizer setting of this song, or of its album, takes over.
    func useEqualizer(for track: MusicTrack) {
        EQSettings.shared.playing(song: model.key(track.id), album: track.albumID.map { model.key($0) })
    }

    private func computeNextIndex() -> Int? {
        guard !queue.isEmpty else { return nil }
        if repeatMode == .one { return index }
        if index + 1 < queue.count { return index + 1 }
        return repeatMode == .all ? 0 : nil
    }

    /// Queues the following song so it starts without a gap (or waits on the second player for a crossfade).
    private func prepareNext() {
        queueChanged()
        // During a crossfade the next song is already playing; it's prepared again once the fade is done.
        guard let currentItem, !fading else { return }
        if let nextItem, player.items().contains(nextItem) { player.remove(nextItem) }
        idle.pause()
        idle.removeAllItems()
        nextItem = nil
        nextIndex = nil
        nextOnIdle = false
        guard let candidate = computeNextIndex(), let item = makeItem(for: queue[candidate].track) else { return }
        nextIndex = candidate
        nextItem = item
        if Self.crossfadeSeconds > 0 || !player.items().contains(currentItem) {
            nextOnIdle = true
            idle.volume = 0
            idle.insert(item, after: nil)
        } else {
            player.insert(item, after: currentItem)
        }
    }

    private func didAdvance(to newIndex: Int, item: AVPlayerItem) {
        finishCurrentTrack()
        index = newIndex
        currentItem = item
        nextItem = nil
        nextIndex = nil
        seekState.reset()
        position = 0
        startedAt = Date()
        if let track = current { player.volume = volume(for: track) }
        prepareNext()
        if let track = current { trackDidStart(track) }
        // The next song may have failed to load while this one was still playing.
        if item.status == .failed { itemDidFail(item) }
    }

    private func beginCrossfade(length: TimeInterval) {
        guard !fading, let target = nextIndex, let item = nextItem else { return }
        fading = true
        fadeTarget = (target, item)
        let outgoing = players[active]
        let incoming = players[1 - active]
        let outgoingVolume = outgoing.volume
        let incomingVolume = volume(for: queue[target].track)
        incoming.volume = length > 0.05 ? 0 : incomingVolume
        incoming.play()
        guard length > 0.05 else { finishFade(); return }
        let started = Date()
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                let t = min(1, Date().timeIntervalSince(started) / length)
                outgoing.volume = outgoingVolume * Float(cos(t * .pi / 2))
                incoming.volume = incomingVolume * Float(sin(t * .pi / 2))
                if t >= 1 {
                    timer.invalidate()
                    self?.finishFade()
                }
            }
        }
    }

    private func finishFade() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        guard fading, let target = fadeTarget else { fading = false; return }
        let old = players[active]
        old.pause()
        old.removeAllItems()
        old.volume = 1
        active = 1 - active
        fading = false
        fadeTarget = nil
        didAdvance(to: target.index, item: target.item)
    }

    /// Completes a crossfade in progress immediately (used before pausing or seeking).
    private func settleFade() {
        if fading { finishFade() }
    }

    private func cancelFade() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        fading = false
        fadeTarget = nil
        players.forEach { $0.volume = 1 }
    }

    private func itemDidEnd(_ item: AVPlayerItem) {
        guard item === currentItem else { return }
        if let target = nextIndex, let following = nextItem {
            if player.items().contains(following) {
                didAdvance(to: target, item: following)     // gapless: the queue already moved on
            } else {
                beginCrossfade(length: 0)                   // crossfade never started (for example after a seek)
            }
        } else if let following = computeNextIndex() {
            load(at: following, autoplay: isPlaying)        // the next song wasn't prepared yet
        } else {
            // End of the queue: get ready to play from the top.
            isPlaying = false
            load(at: 0, autoplay: false)
        }
    }

    private func itemDidFail(_ item: AVPlayerItem, detail: String? = nil) {
        guard item === currentItem, item !== recoveringItem else { return }
        let wasPlaying = isPlaying
        // A connection hiccup is common: try the same song once more before giving up.
        if let track = current, retriedTrackID != track.id {
            retriedTrackID = track.id
            recoveringItem = item
            Task {
                await self.model.recoverConnection()        // the server may have another address by now
                guard item === self.currentItem else { return }
                let heard = self.listened, began = self.startedAt
                self.listened = 0       // it's still the same listen, so don't scrobble it twice
                self.load(at: self.index, autoplay: self.isPlaying, startAt: self.position)
                self.listened = heard
                self.startedAt = began
            }
            return
        }
        failuresInARow += 1
        model.errorMessage = "“\(current?.title ?? "This song")” can't be played: \(detail ?? PlayerEngine.describe(item))"
        if wasPlaying, failuresInARow < 3 {
            next()
        } else {
            // Several songs in a row failed, so it's the connection: stop here instead of racing through the queue.
            failuresInARow = 0
            retriedTrackID = nil
            generation += 1
            cancelFade()
            players.forEach { $0.pause(); $0.removeAllItems() }
            currentItem = nil       // play() opens the song again at the same spot
            nextItem = nil
            nextIndex = nil
            isPlaying = false
            isBuffering = false
            updateNowPlaying()
        }
    }

    // MARK: - Periodic work

    private func tick() {
        guard current != nil, let currentItem, currentItem.status != .failed else { return }
        let status = player.timeControlStatus
        let buffering = status == .waitingToPlayAtSpecifiedRate && isPlaying
        if isBuffering != buffering { isBuffering = buffering }
        let time = player.currentTime().seconds
        let settled = seekState.isSettled(playerTime: time, target: position, isPlaying: status == .playing)
        if settled, time.isFinite, time != position { position = time }
        guard isPlaying else { return }
        syncCounter += 0.5
        if syncCounter >= 30 { syncCounter = 0; queueChanged() }
        if status == .playing {
            listened += 0.5
            model.stats.add(0.5, bookKey: StatsStore.musicKey)
            playedSinceLoad += 0.5
            if playedSinceLoad > 10 { failuresInARow = 0; retriedTrackID = nil }
        }
        guard settled else { return }
        let fade = min(Self.crossfadeSeconds, duration / 3)
        if fade > 0, !fading, nextOnIdle, nextItem != nil, duration > 0, duration - position <= fade, position > 1 {
            beginCrossfade(length: fade)
        }
    }

    // MARK: - Volume leveling

    private func volume(for track: MusicTrack) -> Float {
        guard Self.levelingEnabled, let gain = track.gain, gain.isFinite else { return 1 }
        return Float(min(1, pow(10, gain / 20)))
    }

    // MARK: - Scrobbling

    private func finishCurrentTrack() {
        // Reset right away so a song can never be counted twice.
        let listened = self.listened
        self.listened = 0
        guard let track = current, track.duration > 30 else { return }
        if listened >= min(track.duration / 2, 240) {
            model.lastfm.scrobble(track, startedAt: startedAt)
        }
        if listened >= track.duration * 0.9, let server = model.server {
            let id = track.id
            Task { try? await server.scrobble(id) }
        }
    }

    private func trackDidStart(_ track: MusicTrack) {
        useEqualizer(for: track)
        if isPlaying { model.lastfm.nowPlaying(track) }
        loadArtwork(for: track)
        updateNowPlaying()
        loadLyrics(for: track)
    }

    // MARK: - Artwork and lyrics

    private func loadArtwork(for track: MusicTrack) {
        // Songs of one album share a cover: keep it instead of flashing an empty one.
        if artwork != nil, artworkThumb == track.thumb { return }
        artwork = nil
        artworkThumb = track.thumb
        guard let url = model.imageURL(track.thumb, size: 1024) else { return }
        let id = track.id
        Task {
            let image = await ImagePipeline.shared.image(for: url)
            guard self.current?.id == id else { return }
            self.artwork = image
            self.updateNowPlaying()
        }
    }

    /// Looking lyrics up online was switched on or off.
    func lyricsSettingChanged() {
        if let current { loadLyrics(for: current) }
    }

    private func loadLyrics(for track: MusicTrack) {
        lyrics = nil
        let id = track.id
        let item = currentItem
        Task {
            var parsed: Lyrics?
            if let server = self.model.server {
                var key = track.lyricsKey
                if key == nil, let full = try? await server.metadata(id) {
                    key = full.part?.streams.first { $0.streamType == 4 }?.key
                }
                if let key, let text = try? await server.lyricsText(streamKey: key) { parsed = Lyrics.parse(text) }
            }
            if parsed == nil, let item, let text = try? await item.asset.load(.lyrics) {
                parsed = Lyrics.parse(text)
            }
            if parsed == nil, LRCLIB.isEnabled, self.current?.id == id,
               let text = await LRCLIB.text(name: self.model.key(id), title: track.title, artist: track.artist,
                                            album: track.album, duration: track.duration) {
                parsed = Lyrics.parse(text)
            }
            guard self.current?.id == id else { return }
            self.lyrics = parsed
        }
    }

    // MARK: - Queue sync

    private static let queueFile = "music-queue.json"

    private func queueChanged() {
        guard !restoring else { return }
        queueUpdated = Date()
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.persistQueue()
            self.onQueueChange?()
        }
    }

    private func persistQueue() {
        if let snapshot = snapshot() { AppFiles.save(snapshot, to: Self.queueFile) }
    }

    /// The queue around the current song, for saving and for other devices.
    func snapshot() -> MusicQueueSnapshot? {
        guard let updated = queueUpdated else { return nil }
        let low = max(0, min(index - 3, queue.count))
        let high = min(queue.count, max(low, index + 100))
        return MusicQueueSnapshot(
            updated: updated, device: StatsStore.deviceID,
            tracks: queue[low..<high].map(\.track), index: max(0, index - low),
            position: position, shuffle: shuffle, repeatMode: repeatMode.rawValue, playing: isPlaying
        )
    }

    func exportQueue() -> Data? {
        snapshot().flatMap { try? JSONEncoder().encode($0) }
    }

    /// Adopts a queue from another device, unless this device is playing or has a newer one.
    func mergeQueue(_ data: Data) {
        guard let remote = try? JSONDecoder().decode(MusicQueueSnapshot.self, from: data),
              remote.device != StatsStore.deviceID, !isPlaying,
              remote.updated > (queueUpdated ?? .distantPast) else { return }
        restore(remote)
        persistQueue()
    }

    /// Sets up the queue state (no audio is loaded) so it can be resumed with play.
    private func restore(_ snapshot: MusicQueueSnapshot) {
        restoring = true
        defer { restoring = false }
        generation += 1
        cancelFade()
        players.forEach { $0.pause(); $0.removeAllItems() }
        currentItem = nil
        nextItem = nil
        nextIndex = nil
        isPlaying = false
        queue = snapshot.tracks.map { QueueEntry(track: $0) }
        original = queue
        index = queue.indices.contains(snapshot.index) ? snapshot.index : 0
        position = queue.isEmpty ? 0 : snapshot.position
        shuffle = snapshot.shuffle
        repeatMode = RepeatMode(rawValue: snapshot.repeatMode) ?? .off
        UserDefaults.standard.set(shuffle, forKey: "music.shuffle")
        UserDefaults.standard.set(repeatMode.rawValue, forKey: "music.repeat")
        queueUpdated = snapshot.updated
        seekState.reset()
        lyrics = nil
        artwork = nil
        artworkThumb = nil
        // The lock screen would otherwise keep showing the song from before.
        guard isActive else { return }
        if let track = current {
            loadArtwork(for: track)
            updateNowPlaying()
        } else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }
    }

    // MARK: - System integration

    func activate() {
        guard !isActive else { return }
        isActive = true
        onActivate?()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .default)
        try? session.setActive(true)
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.isEnabled = false
        center.skipForwardCommand.isEnabled = false
        center.changePlaybackRateCommand.isEnabled = false
    }

    /// Called when an audiobook takes over.
    func deactivate() {
        guard isActive else { return }
        if isPlaying { pause() }
        isActive = false
    }

    private func updateNowPlaying() {
        guard isActive, let track = current else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: index,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count,
        ]
        if let image = artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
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
        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { if self?.isActive == true { self?.next() } }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { if self?.isActive == true { self?.previous() } }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let time = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            MainActor.assumeIsolated { if self?.isActive == true { self?.seek(to: time) } }
            return .success
        }
    }

    private func observeNotifications() {
        let center = NotificationCenter.default
        _ = center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            guard let item = note.object as? AVPlayerItem else { return }
            MainActor.assumeIsolated { self?.itemDidEnd(item) }
        }
        _ = center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            guard let item = note.object as? AVPlayerItem else { return }
            MainActor.assumeIsolated { self?.itemDidFail(item) }
        }
        audioEvents.onInterrupted = { [weak self] in
            guard let self, self.isActive, self.isPlaying else { return }
            self.pause()
            self.resumeAfterInterruption = true
        }
        audioEvents.onInterruptionEnded = { [weak self] mayResume in
            guard let self, self.isActive else { return }
            // Only pick up again if it was playing when the call or alarm came in.
            if mayResume, self.resumeAfterInterruption { self.play() }
            self.resumeAfterInterruption = false
        }
        audioEvents.onHeadphonesRemoved = { [weak self] in
            if self?.isActive == true, self?.isPlaying == true { self?.pause() }
        }
    }
}
