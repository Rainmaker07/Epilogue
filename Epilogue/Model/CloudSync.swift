import Foundation

/// Syncs Epilogue's own data between your devices through iCloud key-value storage:
/// metadata overlays, bookmarks, progress and listening stats. Plex data syncs through Plex.
/// Conflicts are resolved per item, newest edit wins. (iCloud allows about 1 MB in total.)
@MainActor
final class CloudSync {
    static let enabledKey = "sync.icloud"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static var isSignedIn: Bool { FileManager.default.ubiquityIdentityToken != nil }

    var onRemoteChange: (() -> Void)?

    private let kv = NSUbiquitousKeyValueStore.default
    private let overlays: OverlayStore
    private let progress: ProgressStore
    private let bookmarks: BookmarkStore
    private let stats: StatsStore
    private var started = false
    private var dirty: Set<String> = []
    private var pushTask: Task<Void, Never>?
    private var exportQueue: (() -> Data?)?
    private var mergeQueue: ((Data) -> Void)?

    private enum Key {
        static let overlays = "overlays"
        static let progress = "progress"
        static let bookmarks = "bookmarks"
        static let queue = "music.queue"
    }

    init(overlays: OverlayStore, progress: ProgressStore, bookmarks: BookmarkStore, stats: StatsStore) {
        self.overlays = overlays
        self.progress = progress
        self.bookmarks = bookmarks
        self.stats = stats
    }

    var statusText: String {
        if !Self.isEnabled { return "Off" }
        return Self.isSignedIn ? "On" : "Not signed in to iCloud"
    }

    /// Connects the music play queue, which is synced like the other data.
    func attachQueue(export: @escaping () -> Data?, merge: @escaping (Data) -> Void) {
        exportQueue = export
        mergeQueue = merge
    }

    func queueDidChange() { markDirty(Key.queue) }

    func start() {
        guard !started else { return }
        started = true
        overlays.onChange = { [weak self] in self?.markDirty(Key.overlays) }
        progress.onChange = { [weak self] in self?.markDirty(Key.progress) }
        bookmarks.onChange = { [weak self] in self?.markDirty(Key.bookmarks) }
        stats.onChange = { [weak self] in self?.markDirty(StatsStore.syncKey) }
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
        for key in [Key.overlays, Key.progress, Key.bookmarks, StatsStore.syncKey, Key.queue] { dirty.insert(key) }
        flushDirty()
    }

    private func pull(changed: [String]?) {
        guard Self.isEnabled else { return }
        func wants(_ key: String) -> Bool { changed?.contains(key) ?? true }

        var overlaysChanged = false
        if wants(Key.overlays), let data = kv.data(forKey: Key.overlays) { overlaysChanged = overlays.merge(data) }
        if wants(Key.progress), let data = kv.data(forKey: Key.progress) { _ = progress.merge(data) }
        if wants(Key.bookmarks), let data = kv.data(forKey: Key.bookmarks) { _ = bookmarks.merge(data) }
        if wants(Key.queue), let data = kv.data(forKey: Key.queue) { mergeQueue?(data) }

        let statKeys = (changed ?? Array(kv.dictionaryRepresentation.keys)).filter { $0.hasPrefix("stats.") }
        for key in statKeys {
            if let data = kv.data(forKey: key) { stats.mergeRemote(key: key, data: data) }
        }
        if overlaysChanged { onRemoteChange?() }
    }

    private func markDirty(_ key: String) {
        guard Self.isEnabled else { return }
        dirty.insert(key)
        guard pushTask == nil else { return }
        pushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.flushDirty()
        }
    }

    private func flushDirty() {
        pushTask = nil
        guard Self.isEnabled else { return }
        for key in dirty {
            let data: Data?
            switch key {
            case Key.overlays: data = overlays.exportData()
            case Key.progress: data = progress.exportData()
            case Key.bookmarks: data = bookmarks.exportData()
            case Key.queue: data = exportQueue?()
            default: data = key == StatsStore.syncKey ? stats.exportData() : nil
            }
            // Stay well below iCloud's 1 MB key-value limit.
            if let data, data.count < 700_000 { kv.set(data, forKey: key) }
        }
        dirty.removeAll()
        kv.synchronize()
    }
}
