import Foundation

/// Opens an EPUB: a zip file with a list of XHTML pages in reading order.
enum EPUB {
    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    static func read(_ data: Data) throws -> EbookText {
        let zip = try Zip(data)
        guard let container = zip.text("META-INF/container.xml"),
              let package = first("rootfile", in: container)?.attributes["full-path"],
              let opf = zip.text(package) else {
            throw Failure(message: "This file isn't an EPUB ebook.")
        }

        var items: [String: String] = [:]
        var order: [String] = []
        for case .tag(let tag) in Markup.tokens(opf) where !tag.isClosing {
            if tag.name == "item", let id = tag.attributes["id"], let href = tag.attributes["href"] {
                items[id] = path(href, from: package)
            } else if tag.name == "itemref", let id = tag.attributes["idref"] {
                order.append(id)
            }
        }
        let pages = order.compactMap { items[$0] }

        // Fonts are often scrambled, which doesn't matter here. Scrambled pages mean the book is copy protected.
        if let encryption = zip.text("META-INF/encryption.xml") {
            let locked = Markup.tokens(encryption).contains { token in
                guard case .tag(let tag) = token, let uri = tag.attributes["uri"] else { return false }
                return pages.contains(path(uri, from: ""))
            }
            if locked { throw Failure(message: "This ebook is copy protected, so it can't be opened.") }
        }

        var book = EbookText()
        for page in pages {
            guard let source = zip.text(page) else { continue }
            let found = paragraphs(source)
            guard !found.isEmpty else { continue }
            let title = found.first { $0.isHeading }?.text ?? "Section \(book.chapters.count + 1)"
            book.add(chapter: title, paragraphs: found)
        }
        guard !book.words.isEmpty else { throw Failure(message: "No text was found in this ebook.") }
        return book
    }

    private static let blocks: Set<String> = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "ul", "ol", "blockquote", "section", "article", "body",
        "table", "tr", "td", "th", "pre", "figure", "figcaption", "header", "footer", "nav", "aside", "dt", "dd", "hr"
    ]
    private static let headings: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]
    private static let hidden: Set<String> = ["head", "script", "style"]

    /// The readable text of a page, one entry per paragraph.
    static func paragraphs(_ source: String) -> [(text: String, isHeading: Bool)] {
        var result: [(text: String, isHeading: Bool)] = []
        var current = ""
        var isHeading = false
        var skipping = 0

        func flush() {
            let text = current.split { $0.isWhitespace }.joined(separator: " ")
            if !text.isEmpty { result.append((text, isHeading)) }
            current = ""
        }

        for token in Markup.tokens(source) {
            switch token {
            case .text(let text):
                if skipping == 0 { current += text }
            case .tag(let tag):
                if hidden.contains(tag.name), !tag.isEmpty {
                    skipping = max(0, skipping + (tag.isClosing ? -1 : 1))
                } else if tag.name == "br" {
                    current += " "
                } else if blocks.contains(tag.name) {
                    flush()
                    isHeading = headings.contains(tag.name) && !tag.isClosing
                }
            }
        }
        flush()
        return result
    }

    private static func first(_ name: String, in source: String) -> Markup.Tag? {
        for case .tag(let tag) in Markup.tokens(source) where tag.name == name && !tag.isClosing { return tag }
        return nil
    }

    /// `href` as written inside the file at `base`, as a path inside the zip.
    static func path(_ href: String, from base: String) -> String {
        let plain = String(href.prefix { $0 != "#" })
        let decoded = plain.removingPercentEncoding ?? plain
        var parts = base.split(separator: "/").dropLast().map(String.init)
        for part in decoded.split(separator: "/") {
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
            } else if part != "." {
                parts.append(String(part))
            }
        }
        return parts.joined(separator: "/")
    }
}

/// Just enough of the zip format to take files out of an EPUB.
struct Zip {
    private struct Entry {
        var method: Int
        var compressedSize: Int
        var size: Int
        var offset: Int
    }

    private let bytes: [UInt8]
    private var entries: [String: Entry] = [:]
    /// No page of a book is anywhere near this big.
    private static let largest = 64_000_000

    init(_ data: Data) throws {
        bytes = [UInt8](data)
        let broken = EPUB.Failure(message: "This file is damaged or isn't an EPUB ebook.")
        guard bytes.count >= 22 else { throw broken }
        // The table of contents is found from the end of the file.
        var end = bytes.count - 22
        while end >= 0, !(bytes[end] == 0x50 && bytes[end + 1] == 0x4B && bytes[end + 2] == 5 && bytes[end + 3] == 6) {
            end -= 1
            if bytes.count - end > 66_000 { throw broken }
        }
        guard end >= 0 else { throw broken }
        let count = number(end + 10, 2)
        var at = number(end + 16, 4)
        for _ in 0..<count {
            guard at + 46 <= bytes.count, number(at, 4) == 0x02014B50 else { throw broken }
            let nameLength = number(at + 28, 2)
            let extra = number(at + 30, 2) + number(at + 32, 2)
            guard at + 46 + nameLength <= bytes.count else { throw broken }
            let name = String(decoding: bytes[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self)
            entries[name] = Entry(
                method: number(at + 10, 2), compressedSize: number(at + 20, 4),
                size: number(at + 24, 4), offset: number(at + 42, 4)
            )
            at += 46 + nameLength + extra
        }
    }

    /// `length` bytes from `at`, lowest first.
    private func number(_ at: Int, _ length: Int) -> Int {
        guard at >= 0, at + length <= bytes.count else { return 0 }
        var value = 0
        for index in stride(from: at + length - 1, through: at, by: -1) {
            value = value << 8 | Int(bytes[index])
        }
        return value
    }

    func data(_ name: String) -> Data? {
        guard let entry = entries[name], entry.offset + 30 <= bytes.count, entry.size <= Self.largest else { return nil }
        let start = entry.offset + 30 + number(entry.offset + 26, 2) + number(entry.offset + 28, 2)
        guard start + entry.compressedSize <= bytes.count else { return nil }
        let packed = Array(bytes[start..<(start + entry.compressedSize)])
        switch entry.method {
        case 0: return Data(packed)
        case 8: return Inflate.raw(packed, size: entry.size)
        default: return nil
        }
    }

    func text(_ name: String) -> String? {
        guard let data = data(name) else { return nil }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        return String(decoding: data, as: UTF8.self)
    }
}
