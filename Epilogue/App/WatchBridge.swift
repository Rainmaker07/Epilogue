import UIKit
import WatchConnectivity

/// The phone's side of the Apple Watch remote: carries out what the watch asks and tells it when something changes.
@MainActor
final class WatchBridge: NSObject {
    private let model: AppModel
    private let player: PlayerEngine
    private let music: MusicEngine
    /// Loads the library when the watch wakes the app in the background.
    var ensureReady: (() async -> Bool)?
    private var timer: Timer?
    private var lastSent: WatchState?
    private var lastContextSent = Date.distantPast
    private var lastFaceKey = ""
    private var quietTicks = 0
    /// A music-only account never gets any books: only wait for them once.
    private var waitedForLibrary = false
    /// Chapters as the watch gets them, made once per book.
    private var chapterSource: [Chapter] = []
    private var chapterList: [WatchChapter] = []

    init(model: AppModel, player: PlayerEngine, music: MusicEngine) {
        self.model = model
        self.player = player
        self.music = music
        super.init()
    }

    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pushIfChanged() }
        }
        timer?.tolerance = 0.3
    }

    // MARK: Phone to watch

    private var showsMusic: Bool {
        music.current != nil && (music.isActive || (model.mode == .music && !player.isActive))
    }

    private func makeState() -> WatchState {
        var state = WatchState()
        state.isSignedIn = model.phase != .signedOut
        let shelf = model.continueListening.isEmpty ? model.recentlyAdded : model.continueListening
        state.recents = shelf.prefix(8).map { book in
            WatchBook(
                id: book.id, title: book.title, author: book.author,
                fraction: (model.progressFraction(book) * 100).rounded() / 100,
                remaining: model.remainingTime(book).map { TimeFormat.duration($0) + " left" },
                cover: book.thumb
            )
        }
        if showsMusic, let track = music.current {
            var now = WatchNow(
                id: track.id, title: track.title, subtitle: track.artist, cover: track.thumb,
                position: music.position, start: 0, end: track.duration
            )
            now.isMusic = true
            now.isPlaying = music.isPlaying
            now.isAdvancing = music.isPlaying && !music.isBuffering
            now.isFavourite = model.music.isFavourite(track.id, base: track.rating)
            now.isShuffled = music.shuffle
            state.now = now
        } else if let book = player.book {
            let several = player.chapters.count > 1
            let chapter = several ? player.currentChapter : nil
            var now = WatchNow(
                id: book.id, title: chapter?.title ?? book.title, subtitle: chapter == nil ? book.author : book.title,
                cover: book.thumb, position: player.position, start: chapter?.start ?? 0, end: chapter?.end ?? player.duration
            )
            now.isPlaying = player.isPlaying
            now.isAdvancing = player.isPlaying && !player.isBuffering
            now.rate = Double(player.rate)
            if several {
                // Messages have a size limit; very long lists are cut far beyond what anyone scrolls on a watch.
                now.chapters = watchChapters(player.chapters)
                now.chapterIndex = player.currentChapterIndex
            }
            now.sleepDeadline = player.sleepDeadline
            now.sleepsAtChapterEnd = player.sleepChapterEnd != nil
            now.skipBack = Int(PlayerEngine.skipBackInterval)
            now.skipForward = Int(PlayerEngine.skipForwardInterval)
            state.now = now
        }
        return state
    }

    private func watchChapters(_ chapters: [Chapter]) -> [WatchChapter] {
        if chapters != chapterSource {
            chapterSource = chapters
            chapterList = chapters.prefix(400).map {
                WatchChapter(title: String($0.title.prefix(60)), start: $0.start, end: $0.end)
            }
        }
        return chapterList
    }

    private func pushIfChanged() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled,
              model.phase != .launching else { return }
        // With the watch app closed there's no hurry, so the phone does far less work.
        if session.isReachable {
            quietTicks = 0
        } else {
            quietTicks += 1
            guard quietTicks % 15 == 1 else { return }
        }
        let state = makeState()
        updateWatchFace(state, session: session)
        if let lastSent, state.isEquivalent(to: lastSent) { return }
        guard let data = WatchCoder.encode(state) else { return }
        if session.isReachable {
            session.sendMessageData(data, replyHandler: nil) { [weak self] _ in
                Task { @MainActor in self?.lastSent = nil }     // didn't arrive: send it again
            }
        } else {
            // Nobody is looking: leave the latest state for the next time the watch app opens, without hurry.
            let sameItem = lastSent?.now?.id == state.now?.id && lastSent?.now?.isPlaying == state.now?.isPlaying
            if sameItem, Date().timeIntervalSince(lastContextSent) < 300 { return }
            lastContextSent = Date()
            try? session.updateApplicationContext(["state": data])
        }
        lastSent = state
    }

    /// Watch faces may only be updated about fifty times a day, so only for another book or a clear step forward.
    private func updateWatchFace(_ state: WatchState, session: WCSession) {
        guard session.isComplicationEnabled, let book = state.recents.first else { return }
        let key = "\(book.id)|\(Int(book.fraction * 25))"
        guard key != lastFaceKey, session.remainingComplicationUserInfoTransfers > 0,
              let data = WatchCoder.encode(book) else { return }
        lastFaceKey = key
        session.transferCurrentComplicationUserInfo(["book": data])
    }

    // MARK: Watch to phone

    fileprivate func handle(_ command: WatchCommand) async -> WatchReply {
        // The watch may have woken the app: ask for time to load the library and open a stream.
        var background = UIBackgroundTaskIdentifier.invalid
        background = UIApplication.shared.beginBackgroundTask {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }

        var reply = WatchReply()
        if model.phase == .launching || (model.phase == .ready && model.books.isEmpty && !waitedForLibrary) {
            _ = await ensureReady?()
            if model.phase == .ready { waitedForLibrary = true }
        }
        if case .cover(let path) = command {
            reply.cover = await cover(path)
            return reply
        }
        if case .download(let id) = command {
            reply.download = await download(id)
            if reply.download == nil { reply.error = "Couldn't get this book. Is your Plex server reachable?" }
            return reply
        }
        if case .position(let id) = command {
            reply.position = position(id)
            return reply
        }
        reply.error = await perform(command)
        let state = makeState()
        lastSent = state
        reply.state = state
        return reply
    }

    /// Returns a message when it couldn't be done.
    private func perform(_ command: WatchCommand) async -> String? {
        switch command {
        case .refresh, .cover, .download, .position:
            break
        case .play:
            if showsMusic { music.play() }
            else if player.book != nil { player.play() }
            else if let last = model.continueListening.first { return await start(last) }
        case .pause:
            if showsMusic { music.pause() } else { player.pause() }
        case .skipBack:
            if !showsMusic { player.skipBackward() }
        case .skipForward:
            if !showsMusic { player.skipForward() }
        case .previous:
            if showsMusic { music.previous() } else { player.previousChapter() }
        case .next:
            if showsMusic { music.next() } else { player.nextChapter() }
        case .start(let id):
            guard let book = model.book(id) else { return "This book isn't in your library any more." }
            return await start(book)
        case .chapter(let index):
            guard player.chapters.indices.contains(index) else { return nil }
            player.jump(to: player.chapters[index])
        case .sleep(let minutes):
            player.setSleepTimer(.minutes(minutes))
        case .sleepAtChapterEnd:
            player.setSleepTimer(.endOfChapter)
        case .sleepExtend:
            player.addSleepTime(minutes: 15)
        case .sleepOff:
            player.setSleepTimer(nil)
        case .bookmark:
            guard let book = player.book else { return "Nothing is playing." }
            model.bookmarks.add(
                Bookmark(position: player.position, chapterTitle: player.currentChapter?.title, note: ""),
                for: model.key(book.id)
            )
        case .speed(let rate):
            player.setRate(Float(min(3, max(0.5, rate))))
        case .favourite(let on):
            // Not awaited: the heart answers right away, Plex catches up.
            if let track = music.current { Task { await model.music.setFavourite(track.id, on) } }
        case .shuffle:
            music.toggleShuffle()
        }
        return nil
    }

    private func start(_ book: Book) async -> String? {
        await player.start(book, model: model)
        guard player.book?.id == book.id else { return "Couldn't start this book. Is your Plex server reachable?" }
        // Give the stream a moment, so the watch shows a playing book rather than a paused one.
        for _ in 0..<20 where !player.isPlaying { try? await Task.sleep(for: .milliseconds(100)) }
        return nil
    }

    // MARK: Books kept on the watch

    private func download(_ id: String) async -> WatchDownload? {
        guard let book = model.book(id), let server = model.server, let tracks = try? await model.tracks(for: book), !tracks.isEmpty else { return nil }
        let files = tracks.compactMap { track -> WatchDownload.File? in
            guard let part = track.part else { return nil }
            let ext = URL(fileURLWithPath: part.file ?? "").pathExtension.nonEmpty ?? part.container ?? "m4b"
            return WatchDownload.File(
                id: track.ratingKey, url: server.streamURL(partKey: part.key).absoluteString,
                name: "\(id)-\(track.ratingKey).\(ext)", duration: track.seconds
            )
        }
        var chapters: [Chapter] = []
        var start: TimeInterval = 0
        for (index, track) in tracks.enumerated() {
            chapters.append(Chapter(id: index, title: track.title.nonEmpty ?? "Part \(index + 1)", start: start, end: start + track.seconds))
            start += track.seconds
        }
        if tracks.count == 1, let track = tracks.first, let part = track.part {
            let url = model.downloads.localURL(bookKey: model.key(id), trackID: track.ratingKey) ?? server.streamURL(partKey: part.key)
            let found = await PlayerEngine.chapters(
                trackID: track.ratingKey, server: server, url: url,
                mime: PlayerEngine.mimeType(container: part.container, file: part.file), partKey: part.key
            ).clamped(to: track.seconds)
            chapters = found.count > 1 ? found : []
        }
        return WatchDownload(
            id: id, machine: server.machineIdentifier, title: book.title, author: book.author, cover: book.thumb,
            duration: start, position: model.resumePosition(for: book, tracks: tracks), positionDate: Date(), files: files,
            chapters: chapters.prefix(400).map { WatchChapter(title: String($0.title.prefix(60)), start: $0.start, end: $0.end) },
            skipBack: Int(PlayerEngine.skipBackInterval), skipForward: Int(PlayerEngine.skipForwardInterval), rate: Double(PlayerEngine.generalRate)
        )
    }

    private func position(_ id: String) -> WatchPosition? {
        if player.book?.id == id, player.isPlaying { return WatchPosition(position: player.position, date: Date()) }
        return model.progress.record(for: model.key(id)).map { WatchPosition(position: $0.finished ? 0 : $0.position, date: $0.updatedAt) }
    }

    /// Something was listened to on the watch alone: keep it here and pass it on to Plex.
    fileprivate func listened(_ report: WatchListening) {
        let key = "\(report.machine):\(report.bookID)"
        if report.seconds > 0 {
            model.stats.add(report.seconds, bookKey: key, position: report.position)
            model.stats.flush()
        }
        // Listened to further on another device since then: that counts.
        guard report.date > model.progress.record(for: key)?.updatedAt ?? .distantPast else { return }
        model.progress.update(key, position: report.position, duration: report.duration, finished: report.finished, date: report.date)
        if player.book?.id == report.bookID, !player.isPlaying { player.moveSilently(to: report.position) }
        model.reports.add(PlexReport(
            kind: .progress, machine: report.machine, id: report.fileID, book: report.bookID,
            state: "stopped", time: report.fileTime, duration: report.fileDuration, date: report.date
        ))
        if report.finished {
            model.reports.add(PlexReport(kind: .finished, machine: report.machine, id: report.bookID, book: report.bookID, date: report.date))
        }
    }

    private func cover(_ path: String) async -> Data? {
        guard let url = model.imageURL(path, size: 256),
              let image = await ImagePipeline.shared.image(for: url) else { return nil }
        let side: CGFloat = 120
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let scale = side / max(1, min(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }.jpegData(compressionQuality: 0.75)
    }
}

extension WatchBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // Another watch was paired or put on.
        session.activate()
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        // The watch app was opened: send everything again.
        Task { @MainActor in self.lastSent = nil }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo info: [String: Any] = [:]) {
        guard let data = info["listening"] as? Data, let report = WatchCoder.decode(WatchListening.self, data) else { return }
        Task { @MainActor in self.listened(report) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void) {
        guard let command = WatchCoder.decode(WatchCommand.self, data) else {
            replyHandler(Data())
            return
        }
        Task { @MainActor in
            let reply = await self.handle(command)
            replyHandler(WatchCoder.encode(reply) ?? Data())
        }
    }
}
