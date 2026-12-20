import AVFoundation
import Foundation
import Observation

/// Fills in each book's detailed information (track lists, chapters and the narrator stored in the files' tags)
/// ahead of time, in the background or on demand, and keeps it for offline use.
@MainActor @Observable
final class MetadataIndexer {
    static let embeddedKey = "metadata.embedded"
    static var readsEmbedded: Bool { UserDefaults.standard.object(forKey: embeddedKey) as? Bool ?? true }

    private(set) var embeddedNarrators: [String: [String]]
    private(set) var isRefreshing = false
    private(set) var detailedCount = 0
    private(set) var totalCount = 0
    @ObservationIgnored var onNarratorsChanged: (() -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?

    init() {
        embeddedNarrators = AppFiles.load([String: [String]].self, from: "embedded-narrators.json") ?? [:]
    }

    /// Share of books whose detailed information is saved on this device.
    var fraction: Double { totalCount == 0 ? 0 : Double(detailedCount) / Double(totalCount) }

    func updateCounts(model: AppModel) {
        guard let server = model.server else { return }
        totalCount = model.books.count
        detailedCount = model.books.filter { server.cachedItems("children-\($0.id)") != nil }.count
    }

    /// Fetches details for every book. With `force`, books that already have details are fetched again.
    func refresh(model: AppModel, force: Bool) {
        guard !isRefreshing, model.isOnline, let server = model.server else { return }
        isRefreshing = true
        updateCounts(model: model)
        let books = model.books
        task = Task { [weak self] in
            for book in books {
                guard !Task.isCancelled, NetworkMonitor.isOnlineNow else { break }
                let known = server.cachedItems("children-\(book.id)") != nil
                if known && !force && !(Self.readsEmbedded && self?.needsNarrator(book) == true) {
                    continue
                }
                let tracks = (try? await server.cachedChildren(book.id, preferCache: known && !force)) ?? []
                if force || !known { _ = try? await server.cachedList("/library/metadata/\(book.id)", suffix: "meta-\(book.id)") }
                if Self.readsEmbedded, self?.needsNarrator(book) == true,
                   let track = tracks.first(where: { $0.part != nil }), let part = track.part {
                    let local = model.downloads.localURL(bookKey: model.key(book.id), trackID: track.ratingKey)
                    let url = local ?? server.streamURL(partKey: part.key)
                    let mime = PlayerEngine.mimeType(container: part.container, file: part.file)
                    let names = await Self.embeddedNarrators(url: url, mimeType: mime)
                    self?.store(names, for: book.id)  // an empty result is remembered too, so it isn't retried
                }
                self?.updateCounts(model: model)
            }
            self?.finish(model: model)
        }
    }

    func cancel() { task?.cancel() }

    private func finish(model: AppModel) {
        isRefreshing = false
        updateCounts(model: model)
        AppFiles.save(embeddedNarrators, to: "embedded-narrators.json")
        onNarratorsChanged?()
    }

    private func needsNarrator(_ book: Book) -> Bool {
        book.overlay.narrators.isEmpty && embeddedNarrators[book.id] == nil
    }

    private func store(_ names: [String], for id: String) {
        embeddedNarrators[id] = names
    }

    func clearEmbedded() {
        embeddedNarrators = [:]
        AppFiles.save(embeddedNarrators, to: "embedded-narrators.json")
        onNarratorsChanged?()
    }

    /// Reads the composer tag (where audiobooks keep the narrator) from an M4B or MP3.
    nonisolated static func embeddedNarrators(url: URL, mimeType: String?) async -> [String] {
        var options: [String: Any] = [:]
        if let mimeType { options[AVURLAssetOverrideMIMETypeKey] = mimeType }
        let asset = AVURLAsset(url: url, options: options)
        guard let formats = try? await asset.load(.availableMetadataFormats) else { return [] }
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
