import Foundation

/// A small, forgiving reader for the XML and XHTML inside an ebook. `XMLParser` gives up at the first
/// `&nbsp;` or unclosed tag, and real books have both.
enum Markup {
    struct Tag {
        var name: String
        var attributes: [String: String]
        var isClosing: Bool
        var isEmpty: Bool
    }

    enum Token {
        case tag(Tag)
        case text(String)
    }

    static func tokens(_ source: String) -> [Token] {
        let scalars = Array(source.unicodeScalars)
        var result: [Token] = []
        var index = 0
        var textStart = 0

        func text(_ range: Range<Int>) -> String {
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars[range])
            return String(view)
        }
        func flush(_ end: Int) {
            if end > textStart { result.append(.text(decode(text(textStart..<end)))) }
        }
        func starts(_ prefix: String, at position: Int) -> Bool {
            var offset = position
            for scalar in prefix.unicodeScalars {
                guard offset < scalars.count, scalars[offset] == scalar else { return false }
                offset += 1
            }
            return true
        }
        func end(of marker: String, from position: Int) -> Int {
            var offset = position
            while offset < scalars.count, !starts(marker, at: offset) { offset += 1 }
            return offset
        }

        while index < scalars.count {
            guard scalars[index] == "<", index + 1 < scalars.count else { index += 1; continue }
            if starts("<!--", at: index) {
                flush(index)
                index = min(scalars.count, end(of: "-->", from: index + 4) + 3)
                textStart = index
                continue
            }
            if starts("<![CDATA[", at: index) {
                flush(index)
                let close = end(of: "]]>", from: index + 9)
                result.append(.text(text((index + 9)..<close)))
                index = min(scalars.count, close + 3)
                textStart = index
                continue
            }
            let next = scalars[index + 1]
            // A lone "<" in running text is not a tag.
            guard next == "/" || next == "!" || next == "?" || CharacterSet.letters.contains(next) else { index += 1; continue }
            flush(index)
            var close = index + 1
            var quote: Unicode.Scalar?
            while close < scalars.count {
                let scalar = scalars[close]
                if let open = quote {
                    if scalar == open { quote = nil }
                } else if scalar == "\"" || scalar == "'" {
                    quote = scalar
                } else if scalar == ">" {
                    break
                }
                close += 1
            }
            if next != "!" && next != "?" {
                result.append(.tag(tag(text((index + 1)..<min(close, scalars.count)))))
            }
            index = close + 1
            textStart = index
        }
        flush(scalars.count)
        return result
    }

    private static func tag(_ inside: String) -> Tag {
        var body = Substring(inside)
        let isClosing = body.hasPrefix("/")
        if isClosing { body = body.dropFirst() }
        let isEmpty = body.hasSuffix("/")
        if isEmpty { body = body.dropLast() }

        let nameEnd = body.firstIndex { $0.isWhitespace } ?? body.endIndex
        var name = body[body.startIndex..<nameEnd].lowercased()
        // "opf:item" is an item.
        if let colon = name.lastIndex(of: ":") { name = String(name[name.index(after: colon)...]) }

        var attributes: [String: String] = [:]
        var rest = body[nameEnd...]
        while let equals = rest.firstIndex(of: "=") {
            let words = rest[rest.startIndex..<equals].split { $0.isWhitespace }
            rest = rest[rest.index(after: equals)...].drop { $0.isWhitespace }
            guard let key = words.last, let quote = rest.first, quote == "\"" || quote == "'" else { continue }
            rest = rest.dropFirst()
            let valueEnd = rest.firstIndex(of: quote) ?? rest.endIndex
            attributes[key.lowercased()] = decode(String(rest[rest.startIndex..<valueEnd]))
            rest = valueEnd == rest.endIndex ? rest[valueEnd...] : rest[rest.index(after: valueEnd)...]
        }
        return Tag(name: name, attributes: attributes, isClosing: isClosing, isEmpty: isEmpty)
    }

    private static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "shy": "",
        "mdash": "\u{2014}", "ndash": "\u{2013}", "hellip": "\u{2026}", "lsquo": "\u{2018}", "rsquo": "\u{2019}",
        "ldquo": "\u{201C}", "rdquo": "\u{201D}", "sbquo": "\u{201A}", "bdquo": "\u{201E}", "laquo": "\u{AB}", "raquo": "\u{BB}",
        "auml": "\u{E4}", "ouml": "\u{F6}", "uuml": "\u{FC}", "Auml": "\u{C4}", "Ouml": "\u{D6}", "Uuml": "\u{DC}",
        "szlig": "\u{DF}", "eacute": "\u{E9}", "egrave": "\u{E8}", "agrave": "\u{E0}", "ccedil": "\u{E7}", "copy": "\u{A9}"
    ]

    static func decode(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var rest = Substring(text)
        while let start = rest.firstIndex(of: "&") {
            result += rest[rest.startIndex..<start]
            rest = rest[start...]
            guard let end = rest.prefix(12).firstIndex(of: ";") else {
                result += "&"
                rest = rest.dropFirst()
                continue
            }
            let name = String(rest[rest.index(after: rest.startIndex)..<end])
            var found = entities[name]
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                found = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String($0) }
            } else if name.hasPrefix("#") {
                found = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String($0) }
            }
            result += found ?? String(rest[rest.startIndex...end])
            rest = rest[rest.index(after: end)...]
        }
        return result + rest
    }
}
