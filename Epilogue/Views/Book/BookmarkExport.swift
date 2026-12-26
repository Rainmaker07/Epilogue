import SwiftUI
import UniformTypeIdentifiers

/// Bookmarks and notes as a plain text file, for other apps.
struct BookmarkExport: Transferable, Sendable {
    let name: String
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { Data($0.text.utf8) }
            .suggestedFileName { $0.name + ".txt" }
        ProxyRepresentation(exporting: \.text)
    }

    init(name: String, text: String) {
        // Not every sign is allowed in a file name.
        self.name = name.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>")).joined(separator: "-")
        self.text = text
    }

    static func section(title: String, author: String, notes: String?, bookmarks: [Bookmark]) -> String {
        var lines = [title, author, ""]
        if let notes = notes?.nonEmpty { lines += ["Notes", notes, ""] }
        for bookmark in bookmarks {
            lines.append([TimeFormat.clock(bookmark.position), bookmark.chapterTitle].compactMap { $0 }.joined(separator: "  "))
            if let note = bookmark.note.nonEmpty { lines.append("    " + note) }
        }
        return lines.joined(separator: "\n")
    }
}

extension AppModel {
    /// Nil when there's nothing to export.
    func bookmarkExport(for book: Book) -> BookmarkExport? {
        let list = bookmarks.list(for: key(book.id))
        guard !list.isEmpty || book.overlay.notes?.nonEmpty != nil else { return nil }
        return BookmarkExport(
            name: book.title,
            text: BookmarkExport.section(title: book.title, author: book.author, notes: book.overlay.notes, bookmarks: list)
        )
    }

    var allBookmarksExport: BookmarkExport? {
        let parts = books.compactMap { bookmarkExport(for: $0)?.text }
        return parts.isEmpty ? nil : BookmarkExport(name: "Epilogue bookmarks", text: parts.joined(separator: "\n\n---\n\n"))
    }
}

struct BookmarkShareButton: View {
    let book: Book
    @Environment(AppModel.self) private var model

    var body: some View {
        if let export = model.bookmarkExport(for: book) {
            ShareLink(item: export, preview: SharePreview("Bookmarks: \(book.title)")) {
                Label("Export Bookmarks", systemImage: "square.and.arrow.up")
            }
        }
    }
}
