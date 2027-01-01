import Foundation
import Observation

/// Offline copies of books and music. Files are stored untouched (original M4B/MP3) in Application Support.
/// The system does the downloading, so it goes on while the app is in the background or closed.
@MainActor @Observable
final class DownloadManager {
    /// For the settings: what's saved, or that something is on its way.
    var summary: String {
        if !active.isEmpty { return "Downloading…" }
        return entries.isEmpty ? "None" : "\(entries.count) saved"
    }

    enum State: Equatable {
        case notDownloaded
        case downloading(Double)
        case downloaded
        case failed(String)

        /// What the download button does now, for VoiceOver.
        var actionName: String {
            switch self {
            case .notDownloaded: return "Download"
            case .downloading(let progress): return "Cancel download, \(Int(progress * 100)) percent done"
            case .downloaded: return "Downloaded. Remove download"
            case .failed: return "Download failed. Try again"
            }
        }
    }

    struct Entry: Codable, Hashable {
        var title: String
        var files: [String: String]   // track ratingKey -> file name
        var bytes: Int64
        var completed: Bool
        /// Music download quality in kbps (MP3). nil means the original file.
        var quality: Int?
    }

    /// A download that isn't complete yet. Kept on disk, so it's picked up again after the app was closed.
    private struct Job: Codable {
        struct File: Codable {
            var track: String
            var partKey: String
            var name: String
            /// Set while Plex converts the song to a smaller file; if it can't, the original is taken instead.
            var converted: String?
            var seconds: TimeInterval
            var bytes: Int64?       // nil until it's on this device
        }

        var title: String
        var machine: String
        var quality: Int
        var files: [File]
        var failed = false
        var totalSeconds: TimeInterval { max(1, files.reduce(0) { $0 + $1.seconds }) }
        var bytes: Int64 { files.reduce(0) { $0 + ($1.bytes ?? 0) } }
    }

    private(set) var entries: [String: Entry] { didSet { indexTracks() } }
    /// Track to file name for everything downloaded, so song lists don't search every download for each row.
    @ObservationIgnored private var trackFiles: [String: String] = [:]
    private(set) var active: [String: Double] = [:] {
        didSet {
            let keys = Set(active.keys)
            if keys != downloadingKeys { downloadingKeys = keys }
        }
    }
    /// Which downloads are running, without how far they are: lists that only need this don't redraw with every step.
    private(set) var downloadingKeys: Set<String> = []
    private(set) var failures: [String: String] = [:]
    private var jobs: [String: Job]
    /// For the indicator: what finished since the app started (newest first), failures not looked at yet,
    /// and whether to show the tick that says everything has arrived.
    private(set) var justFinished: [String] = []
    private(set) var newFailures: Set<String> = []
    private(set) var showsTick = false
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    /// Names of downloads whose song list is still being fetched.
    @ObservationIgnored private var pendingTitles: [String: String] = [:]
    /// Files left behind by downloads that no longer exist (made by older versions of the app).
    private(set) var leftoverBytes: Int64 = 0

    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var fractions: [String: Double] = [:]
    @ObservationIgnored private var attempts: [String: Int] = [:]
    @ObservationIgnored private lazy var transfer = DownloadTransfer(owner: self)
    /// The server to download from, wherever it can be reached now.
    @ObservationIgnored var server: (() -> PlexServer?)?
    @ObservationIgnored var reconnect: (() async -> Void)?
    @ObservationIgnored var onCompleted: ((String) -> Void)?

    init() {
        entries = AppFiles.load([String: Entry].self, from: "downloads.json") ?? [:]
        jobs = AppFiles.load([String: Job].self, from: "download-jobs.json") ?? [:]
        indexTracks()
        for (key, job) in jobs {
            if job.failed { failures[key] = "The download was interrupted." } else { active[key] = progress(of: key) }
        }
        downloadingKeys = Set(active.keys)
    }

    private func indexTracks() {
        trackFiles = [:]
        for entry in entries.values where entry.completed { trackFiles.merge(entry.files) { first, _ in first } }
    }

    nonisolated static var folder: URL {
        let url = AppFiles.directory.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
        return url
    }

    var allowsCellular: Bool {
        UserDefaults.standard.object(forKey: "downloads.cellular") as? Bool ?? false
    }

    /// Everything downloads take up, unfinished ones included.
    var totalBytes: Int64 {
        entries.values.reduce(0) { $0 + $1.bytes } + jobs.values.reduce(0) { $0 + $1.bytes } + leftoverBytes
    }

    var hasAnything: Bool { !entries.isEmpty || !jobs.isEmpty || leftoverBytes > 0 }
    var failedKeys: [String] { failures.keys.sorted() }

    func title(for key: String) -> String { entries[key]?.title ?? jobs[key]?.title ?? pendingTitles[key] ?? "Download" }

    /// How far a download has got, in words.
    func progressText(_ key: String) -> String {
        let done = active[key] ?? 0
        if done <= 0 { return !allowsCellular && NetworkMonitor.isExpensiveNow ? "Waiting for Wi-Fi" : "Waiting" }
        let percent = "\(Int(done * 100))%"
        guard let job = jobs[key], job.files.count > 1 else { return percent }
        return "\(job.files.filter { $0.bytes != nil }.count) of \(job.files.count) files · \(percent)"
    }

    func seenFailures() { newFailures = [] }

    /// A download that stopped halfway can carry on; one that never started has to be asked for again.
    func canRetry(_ key: String) -> Bool { jobs[key]?.failed == true }

    func retry(_ key: String) {
        guard let job = jobs[key], job.failed else { return }
        jobs[key]?.failed = false
        failures[key] = nil
        newFailures.remove(key)
        for file in job.files { attempts[taskID(key, file.track)] = nil }
        active[key] = progress(of: key)
        enqueue(key)
    }

    /// What it's called in the downloads list, after a playlist was renamed.
    func rename(_ key: String, title: String) {
        if jobs[key] != nil { jobs[key]?.title = title; saveJobs() }
        if entries[key] != nil { entries[key]?.title = title; persist() }
    }

    func state(for key: String) -> State {
        if let progress = active[key] { return .downloading(progress) }
        if let failure = failures[key] { return .failed(failure) }
        if entries[key]?.completed == true { return .downloaded }
        return .notDownloaded
    }

    /// Cheaper than `state`, and screens that use it don't redraw with every bit of download progress.
    func isDownloaded(_ key: String) -> Bool { entries[key]?.completed == true }
    func isDownloading(_ key: String) -> Bool { downloadingKeys.contains(key) }

    func isDownloaded(track id: String) -> Bool {
        _ = entries     // keeps views following it
        return trackFiles[id] != nil
    }

    /// Finds a downloaded copy of a track in any downloaded album, playlist or book.
    func localURL(forTrack trackID: String) -> URL? {
        guard let name = trackFiles[trackID] else { return nil }
        let url = Self.folder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func localURL(bookKey: String, trackID: String) -> URL? {
        guard let entry = entries[bookKey], entry.completed, let name = entry.files[trackID] else { return nil }
        let url = Self.folder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: Starting

    func download(_ book: Book, model: AppModel) async {
        guard let server = model.server else { return }
        await download(key: model.key(book.id), title: book.title, server: server) {
            try await model.tracks(for: book)
        }
    }

    /// Downloads any set of Plex tracks (an audiobook, a music album or a playlist) under `key`.
    /// Returns once the system has taken it over.
    func download(
        key: String, title: String, server: PlexServer, quality: Int = 0,
        loadTracks: () async throws -> [PlexMetadata]
    ) async {
        guard active[key] == nil else { return }
        failures[key] = nil
        newFailures.remove(key)
        justFinished.removeAll { $0 == key }
        pendingTitles[key] = title
        active[key] = 0
        do {
            let tracks = try await loadTracks()
            guard active[key] != nil else { return }        // cancelled meanwhile
            let stem = key.replacingOccurrences(of: ":", with: "_")
            let files = tracks.compactMap { track -> Job.File? in
                guard let part = track.part else { return nil }
                let ext = URL(fileURLWithPath: part.file ?? "").pathExtension.nonEmpty ?? part.container ?? "m4b"
                let base = "\(stem)_\(track.ratingKey)"
                return Job.File(
                    track: track.ratingKey, partKey: part.key, name: "\(base).\(ext)",
                    converted: quality > 0 ? "\(base)_\(quality).mp3" : nil, seconds: track.seconds
                )
            }
            guard !files.isEmpty else {
                failures[key] = "There were no files to download."
                newFailures.insert(key)
                active[key] = nil
                return
            }
            jobs[key] = Job(title: title, machine: server.machineIdentifier, quality: quality, files: files)
            for file in files { attempts[taskID(key, file.track)] = nil }
            saveJobs()
            enqueue(key)
        } catch {
            if active[key] != nil {
                failures[key] = error.localizedDescription
                newFailures.insert(key)
            }
            active[key] = nil
        }
    }

    private func taskID(_ key: String, _ track: String) -> String { "\(key)|\(track)" }

    /// Hands every file that isn't here yet, and isn't on its way, to the system.
    private func enqueue(_ key: String) {
        guard var job = jobs[key], !job.failed else { return }
        for index in job.files.indices where job.files[index].bytes == nil {
            let file = job.files[index]
            // Already here from an earlier try.
            if let size = Self.size(of: file.converted ?? file.name) {
                if let converted = file.converted { job.files[index].name = converted; job.files[index].converted = nil }
                job.files[index].bytes = size
                continue
            }
            let id = taskID(key, file.track)
            guard tasks[id] == nil, let server = server?(), server.machineIdentifier == job.machine else { continue }
            let url = file.converted == nil
                ? server.streamURL(partKey: file.partKey)
                : server.transcodeURL(trackID: file.track, kbps: job.quality)
            var request = PlexHTTP.request(url, timeout: 120)
            request.allowsCellularAccess = allowsCellular
            tasks[id] = transfer.start(request, id: id)
        }
        jobs[key] = job
        saveJobs()
        finishIfComplete(key)
    }

    /// Continues what was still going on when the app was closed. Needs the server, so it's called once that is known.
    func resume() async {
        for task in await transfer.running() {
            guard let id = task.taskDescription, let (key, _) = split(id), jobs[key]?.failed == false, tasks[id] == nil else {
                if let id = task.taskDescription, tasks[id] !== task { task.cancel() }
                continue
            }
            tasks[id] = task
        }
        sortByServer()
        for key in jobs.keys { enqueue(key) }
        measureLeftovers()
    }

    /// The server has another address: what's still waiting to start would go to the old one.
    func serverMoved() {
        sortByServer()
        for (key, job) in jobs where !job.failed {
            for file in job.files where file.bytes == nil {
                let id = taskID(key, file.track)
                guard let task = tasks[id], task.countOfBytesReceived == 0 else { continue }
                tasks[id] = nil
                task.cancel()
            }
            enqueue(key)
        }
    }

    /// Downloads from another server wait out of sight until it's chosen again.
    private func sortByServer() {
        guard let machine = server?()?.machineIdentifier else { return }
        for (key, job) in jobs where !job.failed {
            if job.machine != machine {
                active[key] = nil
                stopTasks(of: key)
            } else if active[key] == nil {
                active[key] = progress(of: key)
            }
        }
    }

    /// "Download over cellular" was switched: what's queued has to follow.
    func cellularSettingChanged() {
        for (key, job) in jobs where !job.failed {
            for file in job.files where file.bytes == nil {
                let id = taskID(key, file.track)
                // Switched on: only what hasn't started needs a new request. Switched off: all of it.
                guard let task = tasks[id], !allowsCellular || task.countOfBytesReceived == 0 else { continue }
                tasks[id] = nil
                fractions[id] = nil
                task.cancel()
            }
            enqueue(key)
        }
    }

    // MARK: What the system reports

    private func split(_ id: String) -> (key: String, track: String)? {
        guard let bar = id.lastIndex(of: "|") else { return nil }
        return (String(id[..<bar]), String(id[id.index(after: bar)...]))
    }

    private func progress(of key: String) -> Double {
        guard let job = jobs[key] else { return 0 }
        let done = job.files.reduce(0.0) { sum, file in
            sum + file.seconds * (file.bytes != nil ? 1 : fractions[taskID(key, file.track)] ?? 0)
        }
        return min(1, done / job.totalSeconds)
    }

    fileprivate func progressed(_ id: String, fraction: Double) {
        fractions[id] = fraction
        guard let (key, _) = split(id), let shown = active[key] else { return }
        let value = progress(of: key)
        // Small steps only, so a long download doesn't keep redrawing the lists that show it.
        if abs(value - shown) >= 0.005 { active[key] = value }
    }

    /// The file has to be moved before this returns; the system deletes it right after.
    fileprivate func received(_ task: URLSessionDownloadTask, id: String, at temporary: URL) {
        guard let (key, track) = split(id), var job = jobs[key],
              let index = job.files.firstIndex(where: { $0.track == track }), job.files[index].bytes == nil else { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        let size = (try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber)?.int64Value ?? 0
        let file = job.files[index]
        let converted = file.converted != nil
        guard (200..<300).contains(status), size >= (converted ? 20_000 : 1) else {
            tasks[id] = nil
            if converted {
                // Conversion isn't available: get the original file instead.
                job.files[index].converted = nil
                jobs[key] = job
                enqueue(key)
            } else {
                fail(key, "The Plex server answered with HTTP \(status).")
            }
            return
        }
        let name = file.converted ?? file.name
        let destination = Self.folder.appendingPathComponent(name)
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: temporary, to: destination)
        } catch {
            fail(key, error.localizedDescription)
            return
        }
        job.files[index].name = name
        job.files[index].converted = nil
        job.files[index].bytes = size
        jobs[key] = job
        tasks[id] = nil
        fractions[id] = nil
        saveJobs()
        active[key] = progress(of: key)
        finishIfComplete(key)
    }

    fileprivate func ended(_ task: URLSessionTask, id: String, error: Error?) {
        // Cancelled on purpose, or replaced by a newer try.
        guard let error, let (key, _) = split(id), let job = jobs[key], !job.failed,
              tasks[id] == nil || tasks[id] === task else { return }
        // Stopped because another server was chosen.
        if let machine = server?()?.machineIdentifier, job.machine != machine { return }
        tasks[id] = nil
        fractions[id] = nil
        attempts[id, default: 0] += 1
        guard attempts[id, default: 0] < 4 else { fail(key, error.localizedDescription); return }
        Task {
            // Usually a connection that dropped; the server may have another address by now.
            await reconnect?()
            enqueue(key)
        }
    }

    private func finishIfComplete(_ key: String) {
        guard let job = jobs[key], job.files.allSatisfy({ $0.bytes != nil }) else { return }
        entries[key] = Entry(
            title: job.title,
            files: Dictionary(job.files.map { ($0.track, $0.name) }, uniquingKeysWith: { first, _ in first }),
            bytes: job.bytes, completed: true, quality: job.quality > 0 ? job.quality : nil
        )
        jobs[key] = nil
        active[key] = nil
        failures[key] = nil
        newFailures.remove(key)
        saveJobs()
        persist()
        justFinished.removeAll { $0 == key }
        justFinished.insert(key, at: 0)
        if active.isEmpty { flashTick() }
        onCompleted?(key)
    }

    /// The files that did arrive stay, so trying again continues from there.
    private func fail(_ key: String, _ message: String) {
        jobs[key]?.failed = true
        failures[key] = message
        newFailures.insert(key)
        active[key] = nil
        stopTasks(of: key)
        saveJobs()
    }

    private func flashTick() {
        showsTick = true
        tickTask?.cancel()
        tickTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { showsTick = false }
        }
    }

    private func stopTasks(of key: String) {
        for (id, task) in tasks where split(id)?.key == key {
            tasks[id] = nil
            fractions[id] = nil
            task.cancel()
        }
    }

    // MARK: Removing

    /// Stops a download and deletes what had arrived.
    func cancel(_ key: String) {
        let job = jobs.removeValue(forKey: key)
        active[key] = nil
        failures[key] = nil
        newFailures.remove(key)
        stopTasks(of: key)
        if let job { removeFiles(job.files.map(\.name) + job.files.compactMap(\.converted)) }
        saveJobs()
    }

    func remove(_ key: String) {
        if jobs[key] != nil { cancel(key) }
        let removed = entries.removeValue(forKey: key)
        failures[key] = nil
        newFailures.remove(key)
        justFinished.removeAll { $0 == key }
        if let removed { removeFiles(Array(removed.files.values)) }
        persist()
    }

    func removeAll() {
        for key in Set(entries.keys).union(jobs.keys) { remove(key) }
        failures = [:]
        for file in Self.files() { try? FileManager.default.removeItem(at: file) }
        leftoverBytes = 0
    }

    private func removeFiles(_ names: [String]) {
        // An album and a playlist can share a song: keep files another download still uses.
        let used = Set(entries.values.flatMap(\.files.values))
        for name in names where !used.contains(name) {
            try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(name))
        }
    }

    private func measureLeftovers() {
        let known = Set(entries.values.flatMap(\.files.values)).union(jobs.values.flatMap { $0.files.flatMap { [$0.name, $0.converted ?? ""] } })
        leftoverBytes = Self.files().filter { !known.contains($0.lastPathComponent) }
            .reduce(0) { $0 + (Self.size(of: $1.lastPathComponent) ?? 0) }
    }

    private static func files() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

    private static func size(of name: String) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.size] as? NSNumber)?.int64Value
    }

    private func persist() { AppFiles.save(entries, to: "downloads.json") }
    private func saveJobs() { AppFiles.save(jobs, to: "download-jobs.json") }

    /// The system started the app only to hand over finished files; it wants to hear when that's done.
    func handleBackgroundEvents(_ done: @escaping () -> Void) { transfer.finished = done }
}

/// The system's side of downloading.
private final class DownloadTransfer: NSObject, URLSessionDownloadDelegate {
    private weak var owner: DownloadManager?
    private var session: URLSession!
    @MainActor var finished: (() -> Void)?

    @MainActor
    init(owner: DownloadManager) {
        self.owner = owner
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: "epilogue.downloads")
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.httpMaximumConnectionsPerHost = 2        // a small server has other things to do
        config.timeoutIntervalForResource = 3 * 24 * 3600
        // On the main queue: files are moved as soon as they arrive, and everything stays in order.
        session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }

    func start(_ request: URLRequest, id: String) -> URLSessionDownloadTask {
        let task = session.downloadTask(with: request)
        task.taskDescription = id
        task.resume()
        return task
    }

    func running() async -> [URLSessionDownloadTask] {
        await session.allTasks.compactMap { $0 as? URLSessionDownloadTask }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0, let id = downloadTask.taskDescription else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        MainActor.assumeIsolated { owner?.progressed(id, fraction: fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription else { return }
        MainActor.assumeIsolated { owner?.received(downloadTask, id: id, at: location) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = task.taskDescription else { return }
        MainActor.assumeIsolated { owner?.ended(task, id: id, error: error) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            finished?()
            finished = nil
        }
    }
}
