import CoreSpotlight
import Foundation

/// Puts your audiobooks in the iPhone's own search.
@MainActor
enum LibrarySpotlight {
    private static let domain = "books"
    private static let signatureKey = "spotlight.signature"
    private static var task: Task<Void, Never>?

    static func update(_ books: [Book]) {
        guard CSSearchableIndex.isIndexingAvailable(), !books.isEmpty else { return }
        // The library is rebuilt often; only the last one counts.
        task?.cancel()
        task = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            await index(books)
        }
    }

    static func clear() {
        task?.cancel()
        UserDefaults.standard.removeObject(forKey: signatureKey)
        Task { try? await CSSearchableIndex.default().deleteAllSearchableItems() }
    }

    nonisolated private static func index(_ books: [Book]) async {
        let lines = books.map { "\($0.id)|\($0.title)|\($0.author)|\($0.narrators.joined())|\($0.series ?? "")" }
        let signature = checksum(lines.joined(separator: "\n"))
        guard UserDefaults.standard.string(forKey: signatureKey) != signature else { return }
        let items = books.map { book in
            let details = CSSearchableItemAttributeSet(contentType: .audio)
            details.title = book.title
            details.displayName = book.title
            details.contentDescription = [book.author, book.seriesLabel].compactMap { $0 }.joined(separator: "\n")
            details.artist = book.author
            details.performers = book.narrators
            details.keywords = book.narrators + book.genres + [book.series].compactMap { $0 } + ["audiobook"]
            let item = CSSearchableItem(uniqueIdentifier: book.id, domainIdentifier: domain, attributeSet: details)
            item.expirationDate = .distantFuture
            return item
        }
        let searchable = CSSearchableIndex.default()
        do {
            try await searchable.deleteSearchableItems(withDomainIdentifiers: [domain])
            try await searchable.indexSearchableItems(items)
            UserDefaults.standard.set(signature, forKey: signatureKey)
        } catch {}      // tried again the next time the library loads
    }

    /// The same in every launch, unlike Swift's own hash values.
    nonisolated private static func checksum(_ text: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
        return String(hash, radix: 16)
    }
}
