import AVFoundation
import Foundation
import Observation

/// Fills in each book's detailed information (track lists, chapters and the narrator stored in the files' tags)
/// ahead of time, in the background or on demand, and keeps it for offline use.
@MainActor @Observable
final class MetadataIndexer {
    static let embeddedKey = "metadata.embedded"
    static var readsEmbedded: Bool { UserDefaults.standard.object(forKey: embeddedKey) as? Bool ?? true }

    /// By server and book, like everything else that is saved.
    private(set) var embeddedNarrators: [String: [String]]
    private(set) var isRefreshing = false
    private(set) var detailedCount = 0
    private(set) var totalCount = 0
    @ObservationIgnored var onNarratorsChanged: (() -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Books whose files couldn't be read since the app started; they're tried again next time.
    @ObservationIgnored private var unreadable: Set<String> = []
    @ObservationIgnored private var unsaved = 0

    init() {
        embeddedNarrators = AppFiles.load([String: [String]].self, from: "embedded-narrators.json") ?? [:]
    }

    /// Older versions saved these with the book number only.
    func adoptOldNarrators(key: (String) -> String) {
        guard embeddedNarrators.keys.contains(where: { !$0.contains(":") }) else { return }
        embeddedNarrators = Dictionary(
            embeddedNarrators.map { ($0.key.contains(":") ? $0.key : key($0.key), $0.value) }, uniquingKeysWith: { first, _ in first }
        )
        AppFiles.save(embeddedNarrators, to: "embedded-narrators.json")
    }

    /// Share of books whose detailed information is saved on this device.
    var fraction: Double { totalCount == 0 ? 0 : Double(detailedCount) / Double(totalCount) }

    func updateCounts(model: AppModel) {
        guard let server = model.server else { return }
        totalCount = model.books.count
        detailedCount = model.books.filter { server.hasCached("children-\($0.id)") }.count
    }

    /// Fetches details for every book. With `force`, books that already have details are fetched again.
    func refresh(model: AppModel, force: Bool) {
        guard !isRefreshing, model.isOnline, let server = model.server else { return }
        isRefreshing = true
        if force { unreadable = [] }
        updateCounts(model: model)
        let books = model.books
        task = Task { [weak self] in
            for book in books {
                guard !Task.isCancelled, NetworkMonitor.isOnlineNow else { break }
                let key = model.key(book.id)
                let known = server.hasCached("children-\(book.id)")
                if known && !force && !(Self.readsEmbedded && self?.needsNarrator(book, key) == true) {
                    continue
                }
                let tracks = (try? await server.cachedChildren(book.id, preferCache: known && !force)) ?? []
                if force || !known { _ = try? await server.cachedList("/library/metadata/\(book.id)", suffix: "meta-\(book.id)") }
                if Self.readsEmbedded, self?.needsNarrator(book, key) == true,
                   let track = tracks.first(where: { $0.part != nil }), let part = track.part {
                    let local = model.downloads.localURL(bookKey: key, trackID: track.ratingKey)
                    let url = local ?? server.streamURL(partKey: part.key)
                    let mime = PlayerEngine.mimeType(container: part.container, file: part.file)
                    if let names = await Self.embeddedNarrators(url: url, mimeType: mime) {
                        self?.store(names, for: key)  // "no narrator in this file" is remembered too, so it isn't read again
                    } else {
                        self?.unreadable.insert(key)
                    }
                }
                if !known, server.hasCached("children-\(book.id)") { self?.detailedCount += 1 }
            }
            self?.finish(model: model)
        }
    }

    func cancel() { task?.cancel() }

    private func finish(model: AppModel) {
        isRefreshing = false
        updateCounts(model: model)
        save()
    }

    private func save() {
        guard unsaved > 0 else { return }
        unsaved = 0
        AppFiles.save(embeddedNarrators, to: "embedded-narrators.json")
        onNarratorsChanged?()
    }

    private func needsNarrator(_ book: Book, _ key: String) -> Bool {
        book.overlay.narrators.isEmpty && embeddedNarrators[key] == nil && !unreadable.contains(key)
    }

    private func store(_ names: [String], for key: String) {
        embeddedNarrators[key] = names
        unsaved += 1
        if unsaved >= 25 { save() }     // a long run isn't lost if the app is closed halfway
    }

    func clearEmbedded() {
        embeddedNarrators = [:]
        unreadable = []
        AppFiles.save(embeddedNarrators, to: "embedded-narrators.json")
        onNarratorsChanged?()
    }

    /// Reads the composer tag (where audiobooks keep the narrator) from an M4B or MP3. Nil when the file couldn't be opened.
    nonisolated static func embeddedNarrators(url: URL, mimeType: String?) async -> [String]? {
        let asset = PlexStreamLoader.makeAsset(url: url, mime: mimeType)
        guard let formats = try? await asset.load(.availableMetadataFormats) else { return nil }
        for format in formats {
            guard let items = try? await asset.loadMetadata(for: format) else { continue }
            for item in items {
                let identifier = item.identifier?.rawValue.lowercased() ?? ""
                guard identifier.hasSuffix("©wrt") || identifier.hasSuffix("/tcom") || identifier.contains("composer"),
                      let value = try? await item.load(.stringValue) else { continue }
                let names = value
                    .replacingOccurrences(of: " & ", with: ";")
                    .replacingOccurrences(of: " and ", with: ";")
                    .split(separator: ";")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !names.isEmpty { return names }
            }
        }
        return []
    }
}
