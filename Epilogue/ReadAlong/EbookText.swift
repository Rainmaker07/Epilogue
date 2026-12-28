import Foundation

/// An ebook as the reader and the matching see it: chapters of paragraphs of sentences.
struct EbookText {
    struct Sentence {
        var text: String
        var chapter: Int
        var paragraph: Int
        /// Position of its first word among all the words of the book.
        var firstWord: Int
    }

    struct Paragraph {
        var sentences: Range<Int>
        var isHeading: Bool
    }

    struct Chapter {
        var title: String
        var paragraphs: Range<Int>
    }

    var chapters: [Chapter] = []
    var paragraphs: [Paragraph] = []
    var sentences: [Sentence] = []
    /// Every word of the book, simplified for comparing (see `Words`).
    var words: [String] = []

    mutating func add(chapter title: String, paragraphs texts: [(text: String, isHeading: Bool)]) {
        let firstParagraph = paragraphs.count
        for (text, isHeading) in texts {
            let firstSentence = sentences.count
            for piece in isHeading ? [text] : Sentences.split(text) {
                let found = Words.of(piece)
                sentences.append(Sentence(text: piece, chapter: chapters.count, paragraph: paragraphs.count, firstWord: words.count))
                words.append(contentsOf: found)
            }
            if sentences.count > firstSentence {
                paragraphs.append(Paragraph(sentences: firstSentence..<sentences.count, isHeading: isHeading))
            }
        }
        if paragraphs.count > firstParagraph {
            chapters.append(Chapter(title: title, paragraphs: firstParagraph..<paragraphs.count))
        }
    }

    /// The sentence that holds word number `word`.
    func sentence(ofWord word: Int) -> Int? {
        guard !sentences.isEmpty else { return nil }
        var low = 0
        var high = sentences.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if sentences[middle].firstWord <= word { low = middle } else { high = middle - 1 }
        }
        return low
    }
}

enum Words {
    /// "Don’t stop—the carpet-bag!" becomes ["dont", "stop", "the", "carpet", "bag"].
    static func of(_ text: String) -> [String] {
        let plain = text.lowercased()
            .replacingOccurrences(of: "\u{DF}", with: "ss")
            .folding(options: [.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var result: [String] = []
        var word = ""
        for character in plain {
            if character.isLetter || character.isNumber {
                word.append(character)
            } else if character != "'" && character != "\u{2019}" && !word.isEmpty {
                result.append(word)
                word = ""
            }
        }
        if !word.isEmpty { result.append(word) }
        return result
    }
}

enum Sentences {
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "st", "sr", "jr", "vs", "etc", "no", "vol", "ch", "capt", "col", "gen", "lt", "sgt",
        "hr", "fr", "bzw", "ca", "evtl", "ggf", "nr", "str", "usw", "vgl"
    ]
    private static let ends: Set<Character> = [".", "!", "?", "\u{2026}"]
    private static let closers: Set<Character> = ["\"", "'", "\u{201D}", "\u{2019}", "\u{AB}", "\u{BB}", "\u{201C}", ")", "]"]

    static func split(_ paragraph: String) -> [String] {
        let characters = Array(paragraph)
        var result: [String] = []
        var start = 0
        var index = 0

        func cut(_ end: Int) {
            let piece = String(characters[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { result.append(piece) }
            start = end
        }

        while index < characters.count {
            guard ends.contains(characters[index]) else { index += 1; continue }
            var after = index + 1
            while after < characters.count, ends.contains(characters[after]) || closers.contains(characters[after]) { after += 1 }
            var next = after
            while next < characters.count, characters[next].isWhitespace { next += 1 }
            // A sentence ends where a space and then something that can start one follows.
            let starts = next < characters.count && !characters[next].isLowercase
            if next > after, starts, !isShortened(characters, before: index) { cut(after) }
            index = after
        }
        cut(characters.count)
        return result
    }

    /// Whether the full stop at `dot` belongs to "Mr." or an initial rather than ending a sentence.
    private static func isShortened(_ characters: [Character], before dot: Int) -> Bool {
        guard characters[dot] == "." else { return false }
        var start = dot
        while start > 0, characters[start - 1].isLetter { start -= 1 }
        let word = String(characters[start..<dot])
        if word.count == 1 { return word != "I" && word != "a" }
        return abbreviations.contains(word.lowercased())
    }
}
