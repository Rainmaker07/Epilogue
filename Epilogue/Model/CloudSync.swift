import Foundation
import Observation

/// Turns data into what is stored in iCloud and back. Compressed, because all of it together may be about 1 MB.
enum CloudCoder {
    private static let mark = Data("EPZ1".utf8)

    static func pack(_ data: Data) -> Data {
        // Small things stay readable for older versions of the app on your other devices.
        guard data.count > 60_000, let small = try? (data as NSData).compressed(using: .zlib) as Data else { return data }
        return mark + small
    }

    static func unpack(_ data: Data) -> Data {
        guard data.starts(with: mark) else { return data }
        return (try? (Data(data.dropFirst(mark.count)) as NSData).decompressed(using: .zlib) as Data) ?? data
    }
}

/// Syncs Epilogue's own data between your devices through iCloud key-value storage: metadata overlays, bookmarks,
/// progress, listening stats and history, the reading list, goals and the font. Plex data syncs through Plex.
/// Conflicts are resolved per item, newest edit wins. (iCloud allows about 1 MB in total.)
@MainActor @Observable
final class CloudSync {
    static let enabledKey = "sync.icloud"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static var isSignedIn: Bool { FileManager.default.ubiquityIdentityToken != nil }

    @ObservationIgnored var onRemoteChange: (() -> Void)?
    /// What didn't fit in iCloud, by name.
    private(set) var tooLarge: [String] = []

    @ObservationIgnored private let kv = NSUbiquitousKeyValueStore.default
    @ObservationIgnored private let overlays: OverlayStore
    @ObservationIgnored private let progress: ProgressStore
    @ObservationIgnored private let bookmarks: BookmarkStore
    @ObservationIgnored private let stats: StatsStore
    @ObservationIgnored private let home: HomeLayoutStore
    @ObservationIgnored private var started = false
    @ObservationIgnored private var dirty: Set<String> = []
    @ObservationIgnored private var pushTask: Task<Void, Never>?
    @ObservationIgnored private var pushDue = Date.distantFuture
    @ObservationIgnored private var exportQueue: (() -> Data?)?
    @ObservationIgnored private var mergeQueue: ((Data) -> Void)?

    private enum Key {
        static let overlays = "overlays"
        static let progress = "progress"
        static let bookmarks = "bookmarks"
        static let queue = "music.queue"
        static let readingList = "readingList"
        static let preferences = "preferences"
    }

    init(overlays: OverlayStore, progress: ProgressStore, bookmarks: BookmarkStore, stats: StatsStore, home: HomeLayoutStore) {
        self.overlays = overlays
        self.progress = progress
        self.bookmarks = bookmarks
        self.stats = stats
        self.home = home
    }

    var statusText: String {
        if !Self.isEnabled { return "Off" }
        if !Self.isSignedIn { return "Not signed in to iCloud" }
        return tooLarge.isEmpty ? "On" : "Too large: \(tooLarge.joined(separator: ", "))"
    }

    /// Connects the music play queue, which is synced like the other data.
    func attachQueue(export: @escaping () -> Data?, merge: @escaping (Data) -> Void) {
        exportQueue = export
        mergeQueue = merge
    }

    func queueDidChange() { markDirty(Key.queue, soon: false) }

    func start() {
        guard !started else { return }
        started = true
        overlays.onChange = { [weak self] in self?.markDirty(Key.overlays) }
        bookmarks.onChange = { [weak self] in self?.markDirty(Key.bookmarks) }
        home.onReadingListChange = { [weak self] in self?.markDirty(Key.readingList) }
        SyncedPreferences.shared.onChange = { [weak self] in self?.markDirty(Key.preferences) }
        // These change all the time while listening, so they don't hurry (a pause sends them right away).
        progress.onChange = { [weak self] in self?.markDirty(Key.progress, soon: false) }
        stats.onChange = { [weak self] in
            self?.markDirty(StatsStore.syncKey, soon: false)
            self?.markDirty(StatsStore.historyKey, soon: false)
        }
        NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: kv, queue: .main
        ) { [weak self] note in
            let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
            MainActor.assumeIsolated { self?.pull(changed: keys) }
        }
        syncNow()
    }

    /// Pulls everything from iCloud, merges it, then pushes this device's data.
    func syncNow() {
        guard Self.isEnabled else { return }
        kv.synchronize()
        pull(changed: nil)
        dirty.formUnion([Key.overlays, Key.progress, Key.bookmarks, Key.queue, Key.readingList, Key.preferences,
                         StatsStore.syncKey, StatsStore.historyKey])
        schedule(after: 1)
    }

    private func data(_ key: String) -> Data? { kv.data(forKey: key).map(CloudCoder.unpack) }

    private func pull(changed: [String]?) {
        guard Self.isEnabled else { return }
        func wants(_ key: String) -> Bool { changed?.contains(key) ?? true }

        var overlaysChanged = false
        if wants(Key.overlays), let data = data(Key.overlays) { overlaysChanged = overlays.merge(data) }
        if wants(Key.progress), let data = data(Key.progress) { _ = progress.merge(data) }
        if wants(Key.bookmarks), let data = data(Key.bookmarks) { _ = bookmarks.merge(data) }
        if wants(Key.queue), let data = data(Key.queue) { mergeQueue?(data) }
        if wants(Key.readingList), let data = data(Key.readingList) { home.mergeReadingList(data) }
        if wants(Key.preferences), let data = data(Key.preferences) { SyncedPreferences.shared.merge(data) }

        for key in changed ?? Array(kv.dictionaryRepresentation.keys) {
            if key.hasPrefix("stats."), let data = data(key) { stats.mergeRemote(key: key, data: data) }
            if key.hasPrefix("history."), let data = data(key) { stats.mergeRemoteHistory(key: key, data: data) }
        }
        if overlaysChanged { onRemoteChange?() }
    }

    private func markDirty(_ key: String, soon: Bool = true) {
        guard Self.isEnabled else { return }
        dirty.insert(key)
        schedule(after: soon ? 3 : 240)
    }

    private func schedule(after seconds: TimeInterval) {
        let due = Date().addingTimeInterval(seconds)
        guard pushTask == nil || due < pushDue else { return }
        pushTask?.cancel()
        pushDue = due
        pushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await self?.push()
        }
    }

    /// Sends what is waiting without delay (on pause, and when the app goes to the background).
    func pushSoon() { if !dirty.isEmpty { schedule(after: 0.5) } }

    private func push() async {
        pushTask = nil
        guard Self.isEnabled else { return }
        let keys = dirty
        dirty = []
        for key in keys {
            guard let make = exporter(key) else { continue }
            // Encoding a big library takes a moment: not on the main thread.
            let packed = await Task.detached(priority: .utility) { make().map(CloudCoder.pack) }.value
            guard let packed else { continue }
            let name = Self.name(key)
            if fits(packed, key: key) {
                kv.set(packed, forKey: key)
                tooLarge.removeAll { $0 == name }
            } else if !tooLarge.contains(name) {
                tooLarge.append(name)
            }
        }
        kv.synchronize()
    }

    private func fits(_ data: Data, key: String) -> Bool {
        let others = kv.dictionaryRepresentation.filter { $0.key != key }.values.reduce(0) { $0 + (($1 as? Data)?.count ?? 100) }
        return others + data.count < 1_000_000
    }

    private static func name(_ key: String) -> String {
        switch key {
        case Key.overlays: return "book details"
        case Key.progress: return "progress"
        case Key.bookmarks: return "bookmarks"
        case Key.queue: return "music queue"
        case Key.readingList: return "reading list"
        case StatsStore.historyKey: return "history"
        case StatsStore.syncKey: return "stats"
        default: return "settings"
        }
    }

    private func exporter(_ key: String) -> (@Sendable () -> Data?)? {
        func encode<T: Encodable & Sendable>(_ value: T) -> @Sendable () -> Data? { { try? JSONEncoder().encode(value) } }
        switch key {
        case Key.overlays: return encode(overlays.overlays)
        case Key.progress: return encode(progress.records)
        case Key.bookmarks: return encode(bookmarks.bookmarks)
        case Key.readingList: return encode(home.readingMarks)
        case Key.preferences: return encode(SyncedPreferences.shared.export())
        case StatsStore.syncKey: return encode(stats.data)
        case StatsStore.historyKey: return encode(stats.recentSessions())
        case Key.queue:
            let data = exportQueue?()
            return { data }
        default: return nil
        }
    }
}
