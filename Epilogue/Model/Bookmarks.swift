import Foundation
import Observation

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
