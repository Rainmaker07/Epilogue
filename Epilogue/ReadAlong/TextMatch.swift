import Foundation

/// A word the iPhone heard, and when (in seconds of the whole audiobook).
struct TimedWord: Codable, Equatable {
    var text: String
    var start: Double
    var end: Double
}

/// A place where the audio and the ebook are known to line up.
struct TextAnchor: Equatable {
    var time: Double
    var word: Int
}

/// Finds the words that were heard inside the ebook. It looks for runs of three words that occur only once
/// in the book, so it needs no chapter list and isn't thrown by misheard words.
struct TextMatcher {
    /// Three words to the place they start; -1 when they occur more than once.
    private var places: [String: Int] = [:]

    init(words: [String]) {
        guard words.count >= 3 else { return }
        places.reserveCapacity(words.count)
        for index in 0...(words.count - 3) {
            let key = words[index] + " " + words[index + 1] + " " + words[index + 2]
            places[key] = places[key] == nil ? index : -1
        }
    }

    func anchors(for heard: [TimedWord]) -> [TextAnchor] {
        var words: [String] = []
        var times: [Double] = []
        for item in heard {
            for word in Words.of(item.text) {
                words.append(word)
                times.append(item.start)
            }
        }
        guard words.count >= 3 else { return [] }
        var found = [Int](repeating: -1, count: words.count)
        for index in 0...(words.count - 3) {
            let key = words[index] + " " + words[index + 1] + " " + words[index + 2]
            guard let place = places[key], place >= 0 else { continue }
            for offset in 0..<3 where found[index + offset] < 0 { found[index + offset] = place + offset }
        }
        var candidates: [TextAnchor] = []
        for index in words.indices where found[index] >= 0 {
            candidates.append(TextAnchor(time: times[index], word: found[index]))
        }
        return Self.supported(Self.increasing(candidates))
    }

    /// The longest set of anchors that moves forward through the book as time passes.
    static func increasing(_ anchors: [TextAnchor]) -> [TextAnchor] {
        var ends: [Int] = []                                    // index of the smallest last word for each length
        var previous = [Int](repeating: -1, count: anchors.count)
        for index in anchors.indices {
            var low = 0
            var high = ends.count
            while low < high {
                let middle = (low + high) / 2
                if anchors[ends[middle]].word < anchors[index].word { low = middle + 1 } else { high = middle }
            }
            if low > 0 { previous[index] = ends[low - 1] }
            if low == ends.count { ends.append(index) } else { ends[low] = index }
        }
        var result: [TextAnchor] = []
        var index = ends.last ?? -1
        while index >= 0 {
            result.append(anchors[index])
            index = previous[index]
        }
        return result.reversed()
    }

    /// Drops a match with nothing near it: a phrase that happens to turn up elsewhere in the book.
    static func supported(_ anchors: [TextAnchor]) -> [TextAnchor] {
        anchors.indices.filter { index in
            let anchor = anchors[index]
            var near = 0
            for other in max(0, index - 4)...min(anchors.count - 1, index + 4) where other != index {
                if abs(anchors[other].word - anchor.word) <= 80 && abs(anchors[other].time - anchor.time) <= 40 { near += 1 }
            }
            return near >= 3
        }.map { anchors[$0] }
    }
}

/// Turns anchors into answers: which word is being read now, and when is a word read.
struct AudioTextMap {
    private(set) var anchors: [TextAnchor] = []

    init(anchors: [TextAnchor] = []) {
        self.anchors = TextMatcher.increasing(anchors.sorted { ($0.time, $0.word) < ($1.time, $1.word) })
    }

    var isEmpty: Bool { anchors.isEmpty }

    /// Number of anchors for which `isBefore` holds; they are sorted, so these come first.
    private func count(_ isBefore: (TextAnchor) -> Bool) -> Int {
        var low = 0
        var high = anchors.count
        while low < high {
            let middle = (low + high) / 2
            if isBefore(anchors[middle]) { low = middle + 1 } else { high = middle }
        }
        return low
    }

    func word(at time: Double) -> Int? {
        let index = count { $0.time <= time }
        let before = index > 0 ? anchors[index - 1] : nil
        let after = index < anchors.count ? anchors[index] : nil
        if let before, let after, after.time - before.time < 120, after.time > before.time {
            let share = (time - before.time) / (after.time - before.time)
            return before.word + Int(share * Double(after.word - before.word))
        }
        if let before, time - before.time < 20 { return before.word }
        if let after, after.time - time < 10 { return after.word }
        return nil
    }

    func time(ofWord word: Int) -> Double? {
        let index = count { $0.word <= word }
        let before = index > 0 ? anchors[index - 1] : nil
        let after = index < anchors.count ? anchors[index] : nil
        if let before, before.word == word { return before.time }
        if let before, let after, after.word - before.word < 300 {
            let share = Double(word - before.word) / Double(after.word - before.word)
            return before.time + share * (after.time - before.time)
        }
        if let before, word - before.word < 30 { return before.time }
        if let after, after.word - word < 30 { return after.time }
        return nil
    }
}

/// What was heard, set out as sentences and paragraphs for reading.
struct TranscriptParagraph: Identifiable, Equatable {
    var sentences: [[TimedWord]]
    var id: Double { sentences.first?.first?.start ?? 0 }
    var start: Double { id }
    var end: Double { sentences.last?.last?.end ?? id }

    static func group(_ words: [TimedWord]) -> [TranscriptParagraph] {
        var result: [TranscriptParagraph] = []
        var sentences: [[TimedWord]] = []
        var sentence: [TimedWord] = []
        var count = 0

        func endSentence() {
            guard !sentence.isEmpty else { return }
            sentences.append(sentence)
            count += sentence.count
            sentence = []
        }
        func endParagraph() {
            endSentence()
            if !sentences.isEmpty { result.append(TranscriptParagraph(sentences: sentences)) }
            sentences = []
            count = 0
        }

        for word in words {
            if let last = sentence.last ?? sentences.last?.last {
                let pause = word.start - last.end
                if pause > 2.5 {
                    endParagraph()
                } else if pause > 1.2 || sentence.count >= 60 {
                    endSentence()
                }
            }
            sentence.append(word)
            if let character = word.text.last(where: { !"\"'\u{201D}\u{2019})".contains($0) }), ".!?\u{2026}".contains(character) {
                endSentence()
                if sentences.count >= 3 || count >= 45 { endParagraph() }
            }
        }
        endParagraph()
        return result
    }
}
