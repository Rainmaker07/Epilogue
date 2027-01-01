import SwiftUI

/// The ebook, one chapter at a time, with the spoken sentence marked.
struct EbookPage: View {
    let ebook: EbookText
    let duration: TimeInterval
    @Environment(PlayerEngine.self) private var player
    @Environment(\.coverBase) private var cover
    @Environment(\.coverAccent) private var accent
    @AppStorage("read.theme") private var theme = ReaderTheme.paper
    @AppStorage("read.size") private var size: Double = 19
    @AppStorage("read.highlight") private var highlights = true
    @AppStorage("read.follow") private var follows = true
    /// A chapter chosen by hand; nil follows the audio.
    @State private var browsing: Int?
    @State private var notice: String?

    var body: some View {
        let timeline = ReadAlong.shared.timeline
        let current = timeline.word(at: player.position).flatMap { ebook.sentence(ofWord: $0) }
        let chapter = shownChapter(current)
        VStack(spacing: 0) {
            chapterBar(chapter, current: current)
            page(chapter, current: current)
            if let notice {
                Text(notice).font(.ui(.footnote)).padding(8)
            }
        }
        .foregroundStyle(theme.text)
    }

    private func shownChapter(_ current: Int?) -> Int {
        let last = max(0, ebook.chapters.count - 1)
        if let browsing { return min(browsing, last) }
        if let current { return ebook.sentences[current].chapter }
        // Not matched yet: about as far into the ebook as into the audiobook.
        let share = duration > 0 ? player.position / duration : 0
        let word = Int(share * Double(ebook.words.count))
        guard let sentence = ebook.sentence(ofWord: word) else { return 0 }
        return ebook.sentences[sentence].chapter
    }

    private func chapterBar(_ chapter: Int, current: Int?) -> some View {
        HStack {
            Menu {
                ForEach(ebook.chapters.indices, id: \.self) { index in
                    Button(ebook.chapters[index].title) { browsing = index }
                }
            } label: {
                Label(ebook.chapters[chapter].title, systemImage: "chevron.down")
                    .font(.ui(.footnote, .semibold))
                    .lineLimit(1)
            }
            Spacer()
            if browsing != nil {
                Button("Back to my place") { browsing = nil }.font(.ui(.footnote, .semibold))
            } else if current == nil {
                Text("Finding your place\u{2026}").font(.ui(.footnote)).opacity(0.7)
            }
        }
        .tint(theme.text)
        .padding(.horizontal, 24)
        .padding(.vertical, 6)
    }

    private func page(_ chapter: Int, current: Int?) -> some View {
        let paragraph = current.map { ebook.sentences[$0].paragraph }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: size * 0.7) {
                    ForEach(ebook.chapters[chapter].paragraphs, id: \.self) { index in
                        EbookParagraph(
                            ebook: ebook, index: index,
                            current: highlights ? current.flatMap { ebook.paragraphs[index].sentences.contains($0) ? $0 : nil } : nil,
                            size: size, theme: theme, mark: theme.highlight(cover: cover, accent: accent)
                        )
                        .equatable()
                        .id(index)
                    }
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 10)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            // A new chapter starts at its beginning.
            .id(chapter)
            .onChange(of: paragraph, initial: true) {
                guard follows, browsing == nil, let paragraph else { return }
                withAnimation { proxy.scrollTo(paragraph, anchor: .center) }
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            if let sentence = Int(url.lastPathComponent) { play(sentence) }
            return .handled
        })
    }

    private func play(_ sentence: Int) {
        guard ebook.sentences.indices.contains(sentence),
              let time = ReadAlong.shared.timeline.time(ofWord: ebook.sentences[sentence].firstWord) else {
            say("That part hasn't been listened to yet.")
            return
        }
        browsing = nil
        player.seek(to: time, play: true)
    }

    private func say(_ words: String) {
        notice = words
        Task {
            try? await Task.sleep(for: .seconds(2))
            notice = nil
        }
    }
}

/// One paragraph of the ebook, drawn again only when its own marking changes.
private struct EbookParagraph: View, Equatable {
    let ebook: EbookText
    let index: Int
    let current: Int?
    let size: Double
    let theme: ReaderTheme
    let mark: Color

    static func == (a: Self, b: Self) -> Bool {
        a.index == b.index && a.current == b.current && a.size == b.size && a.theme == b.theme && a.mark == b.mark
            && a.ebook.words.count == b.ebook.words.count
    }

    var body: some View {
        let paragraph = ebook.paragraphs[index]
        var text = AttributedString()
        for sentence in paragraph.sentences {
            var piece = AttributedString(ebook.sentences[sentence].text)
            piece.link = URL(string: "epilogue-sentence://play/\(sentence)")
            if sentence == current { piece.backgroundColor = mark }
            text += piece
            if sentence + 1 < paragraph.sentences.upperBound { text += AttributedString(" ") }
        }
        return Text(text)
            .font(paragraph.isHeading ? Font.display(size: size + 5, .bold) : Font.display(size: size))
            .lineSpacing(size * 0.3)
            // The sentences are links only so they can be tapped; they look like ordinary text.
            .tint(theme.text)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What was heard, in paragraphs with their times; the spoken word is marked.
struct TranscriptPage: View {
    @Environment(PlayerEngine.self) private var player
    @Environment(\.coverAccent) private var accent
    @AppStorage("read.size") private var size: Double = 19
    @AppStorage("read.follow") private var follows = true

    var body: some View {
        let paragraphs = ReadAlong.shared.paragraphs
        let position = player.position
        let current = paragraphs.last(where: { $0.start <= position + 0.2 && position < $0.end + 4 })?.id
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(paragraphs) { paragraph in
                        TranscriptRow(paragraph: paragraph, position: paragraph.id == current ? position : nil,
                                      size: size, accent: accent) { player.seek(to: paragraph.start, play: true) }
                            .equatable()
                            .id(paragraph.id)
                    }
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 12)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: current, initial: true) {
                guard follows, let current else { return }
                withAnimation { proxy.scrollTo(current, anchor: .center) }
            }
        }
        .foregroundStyle(.white)
    }
}

/// One paragraph of the transcript. Only the one being spoken gets the position, so the others stay as drawn.
private struct TranscriptRow: View, Equatable {
    let paragraph: TranscriptParagraph
    let position: TimeInterval?
    let size: Double
    let accent: Color
    let play: () -> Void

    static func == (a: Self, b: Self) -> Bool {
        a.paragraph == b.paragraph && a.position == b.position && a.size == b.size && a.accent == b.accent
    }

    var body: some View {
        Button(action: play) {
            VStack(alignment: .leading, spacing: 4) {
                Text(TimeFormat.clock(paragraph.start))
                    .font(.ui(.caption, .semibold).monospacedDigit())
                    .foregroundStyle(accent)
                Text(words)
                    .font(.display(size: size))
                    .lineSpacing(size * 0.3)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var words: AttributedString {
        var text = AttributedString()
        for sentence in paragraph.sentences {
            let start = sentence.first?.start ?? 0
            let end = sentence.last?.end ?? 0
            let speaking = position.map { $0 >= start - 0.2 && $0 < end + 0.3 } ?? false
            let spoken = speaking ? sentence.last(where: { $0.start <= (position ?? 0) + 0.1 })?.start : nil
            for word in sentence {
                var piece = AttributedString(word.text)
                piece.foregroundColor = speaking ? Color.white : Color.white.opacity(0.62)
                if word.start == spoken {
                    piece.backgroundColor = accent
                    piece.foregroundColor = Color.black
                }
                text += piece
                text += AttributedString(" ")
            }
        }
        return text
    }
}
