import AVFoundation
import MediaPlayer
import Observation
import SwiftUI
import WatchConnectivity
import WatchKit

// MARK: - Books on the watch

/// Downloads books straight from the Plex server and keeps them on the watch.
/// The system does the downloading, so it goes on while the app is closed (fastest on the charger, on Wi-Fi).
@MainActor @Observable
final class WatchLibrary {
    static let shared = WatchLibrary()

    private(set) var books: [WatchDownload]
    private(set) var progress: [String: Double] = [:]
    private(set) var failed: Set<String> = []
    @ObservationIgnored private var fractions: [String: Double] = [:]
    @ObservationIgnored private lazy var transfer = WatchTransfer(owner: self)

    private static let folder: URL = {
        var url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Books", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }()
    private static let list = folder.appendingPathComponent("books.plist")

    static func url(_ file: WatchDownload.File) -> URL { folder.appendingPathComponent(file.name) }

    private init() {
        books = (try? Data(contentsOf: Self.list)).flatMap { WatchCoder.decode([WatchDownload].self, $0) } ?? []
        for book in books where !book.isComplete { updateProgress(book) }
    }

    func book(_ id: String) -> WatchDownload? { books.first { $0.id == id } }

    private func save() {
        // Readable while the watch is locked, or playback would stop there.
        if let data = WatchCoder.encode(books) { try? data.write(to: Self.list, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
    }

    func add(_ book: WatchDownload) {
        guard self.book(book.id) == nil else { return }
        books.append(book)
        save()
        failed.remove(book.id)
        startMissing(of: book)
    }

    /// Tries a stopped download again with the server's current addresses. The files that arrived stay.
    func restart(_ fresh: WatchDownload) {
        guard let index = books.firstIndex(where: { $0.id == fresh.id }) else { add(fresh); return }
        let old = books[index]
        var book = fresh
        for i in book.files.indices {
            if let here = old.files.first(where: { $0.id == book.files[i].id && $0.isHere }) { book.files[i] = here }
        }
        for file in old.files where !book.files.contains(where: { $0.name == file.name }) {
            try? FileManager.default.removeItem(at: Self.url(file))
        }
        book.position = old.position
        book.positionDate = old.positionDate
        book.rate = old.rate
        transfer.cancel(prefix: book.id + "|")
        for file in book.files { fractions["\(book.id)|\(file.id)"] = nil }
        books[index] = book
        save()
        failed.remove(book.id)
        startMissing(of: book)
    }

    private func startMissing(of book: WatchDownload) {
        for file in book.files where !file.isHere {
            if let url = URL(string: file.url) { transfer.start(url, id: "\(book.id)|\(file.id)") }
        }
        updateProgress(book)
    }

    /// Picks up downloads that stopped, for example because the watch restarted.
    func resume() async {
        let running = await transfer.running()
        for book in books where !book.isComplete && !failed.contains(book.id) {
            for file in book.files where !file.isHere && !running.contains("\(book.id)|\(file.id)") {
                if let url = URL(string: file.url) { transfer.start(url, id: "\(book.id)|\(file.id)") }
            }
        }
    }

    func remove(_ id: String) {
        guard let index = books.firstIndex(where: { $0.id == id }) else { return }
        transfer.cancel(prefix: id + "|")
        for file in books[index].files { try? FileManager.default.removeItem(at: Self.url(file)) }
        books.remove(at: index)
        progress[id] = nil
        failed.remove(id)
        save()
    }

    func setPosition(_ position: TimeInterval, date: Date = Date(), of id: String) {
        guard let index = books.firstIndex(where: { $0.id == id }) else { return }
        books[index].position = position
        books[index].positionDate = date
        save()
    }

    func setRate(_ rate: Double, of id: String) {
        guard let index = books.firstIndex(where: { $0.id == id }) else { return }
        books[index].rate = rate
        save()
    }

    // MARK: From the system

    func handleBackgroundEvents(_ done: @escaping () -> Void) { transfer.finished = done }

    private func updateProgress(_ book: WatchDownload) {
        let total = max(1, book.duration)
        let done = book.files.reduce(0.0) { $0 + $1.duration * ($1.isHere ? 1 : fractions["\(book.id)|\($1.id)"] ?? 0) }
        progress[book.id] = book.isComplete ? nil : min(1, done / total)
    }

    private func place(_ id: String) -> (book: Int, file: Int)? {
        guard let bar = id.lastIndex(of: "|"), let book = books.firstIndex(where: { $0.id == id[..<bar] }),
              let file = books[book].files.firstIndex(where: { $0.id == id[id.index(after: bar)...] }) else { return nil }
        return (book, file)
    }

    fileprivate func progressed(_ id: String, _ fraction: Double) {
        guard let place = place(id), fraction - (fractions[id] ?? 0) >= 0.01 else { return }
        fractions[id] = fraction
        updateProgress(books[place.book])
    }

    fileprivate func received(_ id: String, at temporary: URL, status: Int) {
        guard let place = place(id) else { return }
        guard (200..<300).contains(status) else { fail(books[place.book].id); return }
        let destination = Self.url(books[place.book].files[place.file])
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: temporary, to: destination)
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: destination.path)
        } catch {
            fail(books[place.book].id)
            return
        }
        books[place.book].files[place.file].isHere = true
        books[place.book].files[place.file].url = ""
        save()
        updateProgress(books[place.book])
        if books[place.book].isComplete { WKInterfaceDevice.current().play(.success) }
    }

    fileprivate func fail(id: String) {
        if let place = place(id), !books[place.book].files[place.file].isHere { fail(books[place.book].id) }
    }

    private func fail(_ bookID: String) {
        failed.insert(bookID)
        progress[bookID] = nil
        transfer.cancel(prefix: bookID + "|")
    }
}

private final class WatchTransfer: NSObject, URLSessionDownloadDelegate {
    private weak var owner: WatchLibrary?
    private var session: URLSession!
    @MainActor var finished: (() -> Void)?

    @MainActor
    init(owner: WatchLibrary) {
        self.owner = owner
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: "epilogue.watch.downloads")
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.httpMaximumConnectionsPerHost = 1
        session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }

    func start(_ url: URL, id: String) {
        let task = session.downloadTask(with: url)
        task.taskDescription = id
        task.resume()
    }

    func running() async -> Set<String> { Set(await session.allTasks.compactMap(\.taskDescription)) }

    func cancel(prefix: String) {
        session.getAllTasks { tasks in
            for task in tasks where task.taskDescription?.hasPrefix(prefix) == true { task.cancel() }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0, let id = downloadTask.taskDescription else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        MainActor.assumeIsolated { owner?.progressed(id, fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        MainActor.assumeIsolated { owner?.received(id, at: location, status: status) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, (error as? URLError)?.code != .cancelled, let id = task.taskDescription else { return }
        MainActor.assumeIsolated { owner?.fail(id: id) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            finished?()
            finished = nil
        }
    }
}

final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        Task { @MainActor in await WatchLibrary.shared.resume() }
    }

    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        for task in backgroundTasks {
            if let download = task as? WKURLSessionRefreshBackgroundTask {
                Task { @MainActor in
                    WatchLibrary.shared.handleBackgroundEvents { download.setTaskCompletedWithSnapshot(false) }
                }
            } else {
                task.setTaskCompletedWithSnapshot(false)
            }
        }
    }
}

// MARK: - Playing on the watch

@MainActor @Observable
final class WatchOfflinePlayer {
    static let shared = WatchOfflinePlayer()

    private(set) var book: WatchDownload?
    private(set) var position: TimeInterval = 0
    private(set) var isPlaying = false
    private(set) var rate: Double = 1
    var problem: String?

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var fileIndex = 0
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var unreported: TimeInterval = 0
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var lastReport = Date.distantPast

    private init() {
        _ = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 10), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        let center = NotificationCenter.default
        _ = center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated { if item === self?.player.currentItem { self?.fileEnded() } }
        }
        _ = center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let began = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
            MainActor.assumeIsolated { if began { self?.pause() } }
        }
        // Headphones pulled out or switched off: the sound stops, and so should the player.
        _ = center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            MainActor.assumeIsolated { self?.pause() }
        }
        let commands = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (WatchOfflinePlayer) -> Void) {
            command.addTarget { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
                return .success
            }
        }
        on(commands.playCommand) { player in Task { await player.play() } }
        on(commands.pauseCommand) { $0.pause() }
        on(commands.togglePlayPauseCommand) { player in player.isPlaying ? player.pause() : player.playSoon() }
        on(commands.skipBackwardCommand) { $0.skip(-1) }
        on(commands.skipForwardCommand) { $0.skip(1) }
        on(commands.previousTrackCommand) { $0.skip(-1) }
        on(commands.nextTrackCommand) { $0.skip(1) }
    }

    var chapterIndex: Int? { book?.chapter(at: position) }

    /// Opens a downloaded book where you were, on whichever device that was.
    func open(_ download: WatchDownload, latest: WatchPosition?) async {
        if book?.id != download.id {
            pause()
            book = download
            rate = download.rate
            position = download.position
        }
        if let latest, latest.date > download.positionDate.addingTimeInterval(2) { position = latest.position }
        if position >= download.duration - 5 { position = 0 }
        load()
        let commands = MPRemoteCommandCenter.shared()
        commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: download.skipBack)]
        commands.skipForwardCommand.preferredIntervals = [NSNumber(value: download.skipForward)]
        await play()
    }

    private func load() {
        guard let book else { return }
        let spot = book.file(at: position)
        fileIndex = spot.index
        let item = AVPlayerItem(url: WatchLibrary.url(book.files[spot.index]))
        item.audioTimePitchAlgorithm = .timeDomain
        player.replaceCurrentItem(with: item)
        moveTo(spot.time)
    }

    private func moveTo(_ time: TimeInterval) {
        isSeeking = true
        player.seek(to: CMTime(seconds: time, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] done in
            guard done else { return }
            Task { @MainActor in self?.isSeeking = false }
        }
    }

    func playSoon() { Task { await play() } }

    func play() async {
        guard book != nil else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio, options: [])
            // Asks for headphones if none are connected.
            guard try await session.activate(options: []) else { return }
        } catch {
            problem = "Connect headphones to your Apple Watch to listen without your iPhone."
            return
        }
        player.playImmediately(atRate: Float(rate))
        isPlaying = true
        updateNowPlaying()
    }

    func pause() {
        guard isPlaying else { return }
        player.pause()
        isPlaying = false
        keep()
        report()
        updateNowPlaying()
    }

    func toggle() { isPlaying ? pause() : playSoon() }

    func skip(_ direction: Int) {
        guard let book else { return }
        seek(to: position + TimeInterval(direction < 0 ? -book.skipBack : book.skipForward))
    }

    func seek(to target: TimeInterval) {
        guard let book else { return }
        position = min(max(0, target), max(0, book.duration - 1))
        let spot = book.file(at: position)
        if spot.index == fileIndex, player.currentItem != nil {
            moveTo(spot.time)
        } else {
            load()
            if isPlaying { player.playImmediately(atRate: Float(rate)) }
        }
        keep()
        updateNowPlaying()
    }

    func setRate(_ value: Double) {
        rate = value
        if isPlaying { player.rate = Float(value) }
        if let book { WatchLibrary.shared.setRate(value, of: book.id) }
        updateNowPlaying()
    }

    /// The book was taken off the watch.
    func close(_ id: String) {
        guard book?.id == id else { return }
        pause()
        player.replaceCurrentItem(with: nil)
        book = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func tick() {
        guard isPlaying, !isSeeking, let book, player.timeControlStatus == .playing else { return }
        let time = player.currentTime().seconds
        guard time.isFinite else { return }
        let new = book.start(ofFile: fileIndex) + time
        if new > position, new - position < 5 { unreported += new - position }
        position = new
        if Date().timeIntervalSince(lastSave) > 15 { keep() }
        if Date().timeIntervalSince(lastReport) > 300 { report() }
    }

    private func fileEnded() {
        guard let book else { return }
        if fileIndex + 1 < book.files.count {
            position = book.start(ofFile: fileIndex + 1)
            load()
            player.playImmediately(atRate: Float(rate))
        } else {
            position = book.duration
            isPlaying = false
            keep()
            report(finished: true)
        }
        updateNowPlaying()
    }

    private func keep() {
        lastSave = Date()
        if let book { WatchLibrary.shared.setPosition(position, of: book.id) }
    }

    /// Queued by the system until the phone is near again.
    private func report(finished: Bool = false) {
        guard let book, WCSession.default.activationState == .activated else { return }
        lastReport = Date()
        let file = book.files[fileIndex]
        let listening = WatchListening(
            machine: book.machine, bookID: book.id, position: position, duration: book.duration, finished: finished,
            date: Date(), seconds: unreported, fileID: file.id,
            fileTime: min(file.duration, max(0, position - book.start(ofFile: fileIndex))), fileDuration: file.duration
        )
        unreported = 0
        if let data = WatchCoder.encode(listening) { WCSession.default.transferUserInfo(["listening": data]) }
    }

    private func updateNowPlaying() {
        guard let book else { return }
        let chapter = chapterIndex.map { book.chapters[$0] }
        let start = chapter?.start ?? 0, end = chapter?.end ?? book.duration
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: chapter?.title ?? book.title,
            MPMediaItemPropertyArtist: chapter == nil ? book.author : book.title,
            MPMediaItemPropertyPlaybackDuration: end - start,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position - start,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0,
        ]
    }
}

// MARK: - Screens

/// Books on the watch, and which others can be put on it.
struct WatchOfflineView: View {
    @Environment(WatchModel.self) private var model
    @State private var library = WatchLibrary.shared
    @State private var asking: String?
    @State private var playing: WatchDownload?

    var body: some View {
        let others = model.state.recents.filter { library.book($0.id) == nil }
        List {
            if !library.books.isEmpty {
                Section {
                    ForEach(library.books) { book in row(book) }
                } footer: {
                    if !library.progress.isEmpty { Text("Quickest on the charger, near Wi-Fi.") }
                }
            }
            if !others.isEmpty {
                Section("Add a book") {
                    ForEach(others) { book in
                        Button { add(book) } label: {
                            HStack {
                                Text(book.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                                Spacer(minLength: 4)
                                if asking == book.id { ProgressView().frame(width: 20) }
                                else { Image(systemName: "arrow.down.circle").foregroundStyle(WatchTheme.tan) }
                            }
                        }
                        .disabled(asking != nil)
                        .accessibilityHint("Downloads this book to your watch")
                    }
                }
            }
            if library.books.isEmpty, others.isEmpty {
                Text("Open Epilogue on your iPhone once to choose books.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("On This Watch")
        .containerBackground(WatchTheme.background, for: .navigation)
        .navigationDestination(item: $playing) { WatchOfflinePlayerView(title: $0.title) }
    }

    private func row(_ book: WatchDownload) -> some View {
        Button {
            if book.isComplete { play(book) }
            else if library.failed.contains(book.id) { retry(book) }
        } label: {
            HStack(spacing: 8) {
                WatchCover(path: book.cover, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    if let progress = library.progress[book.id] {
                        ProgressView(value: progress).tint(WatchTheme.tan)
                    } else if library.failed.contains(book.id) {
                        Text("Stopped. Tap to try again.").font(.system(size: 12)).foregroundStyle(.secondary)
                    } else {
                        Text(TimeFormat.duration(book.duration - book.position) + " left").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .swipeActions {
            Button(role: .destructive) {
                WatchOfflinePlayer.shared.close(book.id)
                library.remove(book.id)
            } label: { Label("Remove", systemImage: "trash") }
        }
    }

    private func add(_ book: WatchBook) {
        asking = book.id
        Task {
            defer { asking = nil }
            guard let reply = await model.ask(.download(bookID: book.id)) else {
                model.problem = "Your iPhone isn't reachable. It's only needed to start a download."
                return
            }
            if let download = reply.download { library.add(download) } else { model.problem = reply.error ?? "Couldn't get this book." }
        }
    }

    /// The server may be somewhere else by now, so the phone is asked for the address again.
    private func retry(_ book: WatchDownload) {
        asking = book.id
        Task {
            defer { asking = nil }
            guard let reply = await model.ask(.download(bookID: book.id)) else {
                model.problem = "Your iPhone isn't reachable. It's only needed to start a download."
                return
            }
            if let fresh = reply.download { library.restart(fresh) } else { model.problem = reply.error ?? "Couldn't get this book." }
        }
    }

    private func play(_ book: WatchDownload) {
        playing = book
        Task {
            // The phone knows if you listened further elsewhere. If it's not around, the watch's own spot is used.
            var latest: WatchPosition?
            if WCSession.default.isReachable { latest = await model.ask(.position(bookID: book.id), timeout: 3)?.position }
            if model.state.now?.isPlaying == true, !(model.state.now?.isMusic ?? true) { model.send(.pause) }
            await WatchOfflinePlayer.shared.open(library.book(book.id) ?? book, latest: latest)
        }
    }
}

struct WatchOfflinePlayerView: View {
    let title: String
    @State private var player = WatchOfflinePlayer.shared
    @State private var showChapters = false

    var body: some View {
        Group {
            if let book = player.book {
                content(book)
            } else {
                ProgressView()
            }
        }
        .containerBackground(WatchTheme.background, for: .navigation)
        .sheet(isPresented: $showChapters) { if let book = player.book { chapters(book) } }
        .alert("Epilogue", isPresented: Binding(get: { player.problem != nil }, set: { if !$0 { player.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(player.problem ?? "")
        }
    }

    private func content(_ book: WatchDownload) -> some View {
        let chapter = player.chapterIndex.map { book.chapters[$0] }
        let start = chapter?.start ?? 0
        let length = max(1, (chapter?.end ?? book.duration) - start)
        let passed = min(length, max(0, player.position - start))
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 0) {
                    MarqueeText(chapter?.title ?? book.title).font(.system(size: 16, weight: .semibold))
                    Text(chapter == nil ? book.author : book.title).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                }
                WatchVolume().frame(width: 20, height: 28)
            }
            VStack(spacing: 2) {
                ProgressView(value: passed, total: length).tint(WatchTheme.tan)
                HStack {
                    Text(TimeFormat.clock(passed))
                    Spacer()
                    Text("-" + TimeFormat.clock(length - passed))
                }
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .padding(.top, 4)
            Spacer(minLength: 2)
            HStack {
                icon("gobackward", "Skip back") { player.skip(-1) }
                Spacer(minLength: 0)
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 22))
                        .frame(width: 48, height: 48)
                        .watchSurface(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                Spacer(minLength: 0)
                icon("goforward", "Skip forward") { player.skip(1) }
            }
            .padding(.horizontal, 4)
            Spacer(minLength: 2)
            HStack(spacing: 6) {
                pill("Chapters") { showChapters = true } content: { Image(systemName: "list.bullet") }
                    .disabled(book.chapters.count < 2)
                pill("Speed") { nextSpeed() } content: { Text(TimeFormat.speed(Float(player.rate))) }
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
        .ignoresSafeArea(edges: .bottom)
        .dynamicTypeSize(.large)
    }

    private func chapters(_ book: WatchDownload) -> some View {
        ScrollViewReader { proxy in
            List(Array(book.chapters.enumerated()), id: \.offset) { index, chapter in
                Button {
                    player.seek(to: chapter.start)
                    showChapters = false
                } label: {
                    Text(chapter.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                        .foregroundStyle(index == player.chapterIndex ? WatchTheme.tan : .white)
                }
                .id(index)
            }
            .onAppear { if let index = player.chapterIndex { proxy.scrollTo(index, anchor: .center) } }
        }
    }

    /// Each tap is the next step; after the fastest comes normal speed again.
    private func nextSpeed() {
        let steps = [1, 1.2, 1.5, 1.75, 2]
        player.setRate(steps.first { $0 > player.rate + 0.01 } ?? 1)
    }

    private func icon(_ name: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 24)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func pill<Content: View>(_ label: String, action: @escaping () -> Void, @ViewBuilder content: () -> Content) -> some View {
        Button(action: action) {
            content()
                .font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .watchSurface(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// The watch's own volume, turned with the crown.
private struct WatchVolume: WKInterfaceObjectRepresentable {
    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl {
        let control = WKInterfaceVolumeControl(origin: .local)
        control.setTintColor(UIColor(red: 0.85, green: 0.66, blue: 0.47, alpha: 1))
        return control
    }

    func updateWKInterfaceObject(_ control: WKInterfaceVolumeControl, context: Context) {
        guard !context.coordinator.focused else { return }
        context.coordinator.focused = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { control.focus() }
    }

    final class Coordinator { var focused = false }
    func makeCoordinator() -> Coordinator { Coordinator() }
}
