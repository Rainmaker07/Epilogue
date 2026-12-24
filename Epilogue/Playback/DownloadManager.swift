import Foundation
import Observation

/// Offline copies of books. Files are stored untouched (original M4B/MP3) in Application Support.
@MainActor @Observable
final class DownloadManager {
    enum State: Equatable {
        case notDownloaded
        case downloading(Double)
        case downloaded
        case failed(String)
    }

    struct Entry: Codable, Hashable {
        var title: String
        var files: [String: String]   // track ratingKey -> file name
        var bytes: Int64
        var completed: Bool
        /// Music download quality in kbps (MP3). nil means the original file.
        var quality: Int?
    }

    private(set) var entries: [String: Entry] { didSet { indexTracks() } }
    /// Track to file name for everything downloaded, so song lists don't search every download for each row.
    @ObservationIgnored private var trackFiles: [String: String] = [:]
    private(set) var active: [String: Double] = [:]
    private(set) var failures: [String: String] = [:]

    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var cancelled: Set<String> = []

    init() {
        entries = AppFiles.load([String: Entry].self, from: "downloads.json") ?? [:]
        indexTracks()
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

    var totalBytes: Int64 { entries.values.reduce(0) { $0 + $1.bytes } }

    func state(for key: String) -> State {
        if let progress = active[key] { return .downloading(progress) }
        if let failure = failures[key] { return .failed(failure) }
        if entries[key]?.completed == true { return .downloaded }
        return .notDownloaded
    }

    /// Cheaper than `state`, and screens that use it don't redraw with every bit of download progress.
    func isDownloaded(_ key: String) -> Bool { entries[key]?.completed == true }

    func isDownloaded(track id: String) -> Bool {
        _ = entries     // keeps views following it
        return trackFiles[id] != nil
    }

    /// Finds a downloaded copy of a track in any downloaded album, playlist or book.
    func localURL(forTrack trackID: String) -> URL? {
        guard trackFiles[trackID] != nil else { return nil }
        for entry in entries.values where entry.completed {
            if let name = entry.files[trackID] {
                let url = Self.folder.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) { return url }
            }
        }
        return nil
    }

    func localURL(bookKey: String, trackID: String) -> URL? {
        guard let entry = entries[bookKey], entry.completed, let name = entry.files[trackID] else { return nil }
        let url = Self.folder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func download(_ book: Book, model: AppModel) async {
        guard let server = model.server else { return }
        await download(key: model.key(book.id), title: book.title, server: server) {
            try await model.tracks(for: book)
        }
    }

    /// Downloads any set of Plex tracks (an audiobook, a music album or a playlist) under `key`.
    func download(
        key: String, title: String, server: PlexServer, quality: Int = 0,
        loadTracks: () async throws -> [PlexMetadata]
    ) async {
        guard active[key] == nil else { return }
        failures[key] = nil
        cancelled.remove(key)
        active[key] = 0
        var entry = Entry(title: title, files: [:], bytes: 0, completed: false, quality: quality > 0 ? quality : nil)
        do {
            let tracks = try await loadTracks()
            let totalSeconds = max(1, tracks.reduce(0) { $0 + $1.seconds })
            var doneSeconds: TimeInterval = 0
            for track in tracks {
                guard let part = track.part, !cancelled.contains(key) else { continue }
                let originalExt = URL(fileURLWithPath: part.file ?? "").pathExtension.nonEmpty ?? part.container ?? "m4b"
                let stem = "\(key.replacingOccurrences(of: ":", with: "_"))_\(track.ratingKey)"
                let weight = track.seconds / totalSeconds
                let base = doneSeconds / totalSeconds
                let progress: (Double) -> Void = { fraction in
                    let value = base + fraction * weight
                    // Small steps only, so a long download doesn't keep redrawing the lists that show it.
                    if let shown = self.active[key], abs(value - shown) >= 0.005 { self.active[key] = value }
                }
                var name = "\(stem).\(originalExt)"
                if quality > 0 {
                    let converted = "\(stem)_\(quality).mp3"
                    if FileManager.default.fileExists(atPath: Self.folder.appendingPathComponent(converted).path) {
                        name = converted
                    } else {
                        let temporary = Self.folder.appendingPathComponent(converted)
                        do {
                            try await fetch(server.transcodeURL(trackID: track.ratingKey, kbps: quality), to: temporary, key: key, progress: progress)
                            let bytes = (try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber)?.int64Value ?? 0
                            if bytes < 20_000 { throw PlexError.invalidResponse }
                            name = converted
                        } catch {
                            try? FileManager.default.removeItem(at: temporary)
                            if cancelled.contains(key) { throw error }
                            // Conversion isn't available: keep the original file instead.
                        }
                    }
                }
                let destination = Self.folder.appendingPathComponent(name)
                if !FileManager.default.fileExists(atPath: destination.path) {
                    try await fetch(server.streamURL(partKey: part.key), to: destination, key: key, progress: progress)
                }
                let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
                entry.files[track.ratingKey] = name
                entry.bytes += size
                doneSeconds += track.seconds
                active[key] = doneSeconds / totalSeconds
            }
            if cancelled.contains(key) {
                removeFiles(entry)
            } else if entry.files.isEmpty {
                failures[key] = "There were no files to download."
            } else {
                entry.completed = true
                entries[key] = entry
                persist()
            }
        } catch {
            // After a failure the finished files stay, so trying again continues from there; a cancel cleans them up.
            if cancelled.contains(key) { removeFiles(entry) } else { failures[key] = error.localizedDescription }
        }
        active[key] = nil
        tasks[key] = nil
    }

    func cancel(_ key: String) {
        cancelled.insert(key)
        tasks[key]?.cancel()
    }

    func remove(_ key: String) {
        if let entry = entries[key] { removeFiles(entry) }
        entries[key] = nil
        failures[key] = nil
        persist()
    }

    func removeAll() {
        for key in entries.keys { remove(key) }
        // Files left behind by downloads that never finished.
        guard active.isEmpty else { return }
        failures = [:]
        for file in (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func removeFiles(_ entry: Entry) {
        for name in entry.files.values {
            try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(name))
        }
    }

    private func persist() {
        AppFiles.save(entries, to: "downloads.json")
    }

    private func fetch(_ url: URL, to destination: URL, key: String, progress: @escaping (Double) -> Void) async throws {
        var request = PlexHTTP.request(url, timeout: 120)
        request.allowsCellularAccess = allowsCellular
        // Use a completion-handler task so the temporary file can be moved before it is deleted.
        var watcher: Task<Void, Never>?
        defer { watcher?.cancel() }     // a failed download never reports "finished", so stop watching it here
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let download = URLSession.shared.downloadTask(with: request) { temp, response, error in
                if let error { continuation.resume(throwing: error); return }
                guard let temp, let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    continuation.resume(throwing: PlexError.invalidResponse)
                    return
                }
                do {
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.moveItem(at: temp, to: destination)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            tasks[key] = download
            let observedProgress = download.progress
            watcher = Task { @MainActor in
                while !Task.isCancelled, !observedProgress.isFinished, !observedProgress.isCancelled {
                    progress(observedProgress.fractionCompleted)
                    try? await Task.sleep(for: .milliseconds(400))
                }
            }
            download.resume()
        }
    }
}

struct Bookmark: Codable, Identifiable, Hashable {
    var id = UUID()
    var position: TimeInterval
    var chapterTitle: String?
    var note: String
    var createdAt = Date()
    var modifiedAt = Date()
    var deleted = false
}

extension Bookmark {
    // Declared in an extension so the memberwise initializer stays available.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        position = try c.decode(TimeInterval.self, forKey: .position)
        chapterTitle = try c.decodeIfPresent(String.self, forKey: .chapterTitle)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        modifiedAt = try c.decodeIfPresent(Date.self, forKey: .modifiedAt) ?? createdAt
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
    }
}

@MainActor @Observable
final class BookmarkStore {
    private(set) var bookmarks: [String: [Bookmark]]
    @ObservationIgnored var onChange: (() -> Void)?

    init() {
        bookmarks = AppFiles.load([String: [Bookmark]].self, from: "bookmarks.json") ?? [:]
    }

    func list(for key: String) -> [Bookmark] {
        (bookmarks[key] ?? []).filter { !$0.deleted }.sorted { $0.position < $1.position }
    }

    func add(_ bookmark: Bookmark, for key: String) {
        var stamped = bookmark
        stamped.modifiedAt = Date()
        bookmarks[key, default: []].append(stamped)
        save()
    }

    func update(_ bookmark: Bookmark, for key: String) {
        guard let index = bookmarks[key]?.firstIndex(where: { $0.id == bookmark.id }) else { return }
        var stamped = bookmark
        stamped.modifiedAt = Date()
        bookmarks[key]?[index] = stamped
        save()
    }

    func delete(_ id: UUID, for key: String) {
        guard let index = bookmarks[key]?.firstIndex(where: { $0.id == id }) else { return }
        bookmarks[key]?[index].deleted = true
        bookmarks[key]?[index].modifiedAt = Date()
        save()
    }

    private func save() {
        AppFiles.save(bookmarks, to: "bookmarks.json")
        onChange?()
    }

    func exportData() -> Data? { try? JSONEncoder().encode(bookmarks) }

    func merge(_ data: Data) -> Bool {
        guard let remote = try? JSONDecoder().decode([String: [Bookmark]].self, from: data) else { return false }
        var changed = false
        for (key, theirs) in remote {
            var mine = bookmarks[key] ?? []
            for bookmark in theirs {
                if let index = mine.firstIndex(where: { $0.id == bookmark.id }) {
                    if bookmark.modifiedAt > mine[index].modifiedAt { mine[index] = bookmark; changed = true }
                } else {
                    mine.append(bookmark)
                    changed = true
                }
            }
            bookmarks[key] = mine
        }
        if changed { AppFiles.save(bookmarks, to: "bookmarks.json") }
        return changed
    }
}
