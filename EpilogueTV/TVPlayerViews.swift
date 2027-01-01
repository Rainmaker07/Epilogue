import SwiftUI

// The full-screen players, the progress bar, and what opens from them.

struct TVNowPlayingView: View {
    @Environment(TVPlayer.self) private var player
    /// Music: false for the full-screen artwork, true for the cover with Up Next beside it.
    @AppStorage("tv.musicSplit") private var split = false

    var body: some View {
        Group {
            if player.current?.isBook == true {
                TVBookPlayer()
            } else if split {
                TVSplitPlayer(split: $split)
            } else {
                TVFullPlayer(split: $split)
            }
        }
        .onPlayPauseCommand { player.togglePlayPause() }
        .tvAlert(Binding(get: { player.errorMessage }, set: { player.errorMessage = $0 }), when: true)
    }
}

/// The cover's own colour, a little deeper towards the bottom.
struct TVCoverBackground: View {
    @Environment(TVPlayer.self) private var player

    var body: some View {
        player.cover.color
            .overlay(LinearGradient(colors: [.clear, .black.opacity(0.25)], startPoint: .center, endPoint: .bottom))
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.5), value: player.cover)
    }
}

struct TVArtwork: View {
    let side: CGFloat
    var radius: CGFloat = 20
    @Environment(TVPlayer.self) private var player

    var body: some View {
        Group {
            if let artwork = player.artwork {
                Image(uiImage: artwork).resizable().scaledToFill()
            } else {
                Rectangle().fill(.white.opacity(0.1))
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 30, y: 18)
    }
}

// MARK: - Progress bar

/// Left and right move through the file; several presses in a row move faster. A click pauses.
struct TVScrubber: View {
    /// Shown between the two times, such as what's left of the whole book.
    var note: String?
    @Environment(TVPlayer.self) private var player
    @FocusState private var focused: Bool
    @State private var lastMove = Date.distantPast
    @State private var presses = 0

    var body: some View {
        let total = max(player.duration, 1)
        let fraction = min(max(player.position / total, 0), 1)
        VStack(spacing: 12) {
            bar(total: total, fraction: fraction)
                .frame(height: 34)
            HStack {
                Text(TimeFormat.clock(player.position))
                Spacer()
                if let note { Text(note) }
                Spacer()
                Text("-" + TimeFormat.clock(max(0, player.duration - player.position)))
            }
            .font(.ui(.callout).monospacedDigit())
            .foregroundStyle(.white.opacity(0.7))
        }
        .focusable()
        .focused($focused)
        .onMoveCommand(perform: move)
        .onTapGesture { player.togglePlayPause() }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(TimeFormat.clock(player.position))
    }

    private func bar(total: TimeInterval, fraction: Double) -> some View {
        let height: CGFloat = focused ? 18 : 10
        let knob: CGFloat = focused ? 34 : 20
        let marks: [Chapter] = player.chapters.count > 1 ? Array(player.chapters.dropFirst()) : []
        return GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25)).frame(height: height)
                Capsule().fill(player.cover.accent).frame(width: width * fraction, height: height)
                ForEach(marks) { chapter in
                    Rectangle()
                        .fill(.black.opacity(0.5))
                        .frame(width: 3, height: height)
                        .offset(x: width * min(chapter.start / total, 1))
                }
                Circle()
                    .fill(.white)
                    .frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 10)
                    .offset(x: width * fraction - knob / 2)
            }
            .frame(height: geometry.size.height)
        }
        .animation(.easeOut(duration: 0.15), value: focused)
    }

    private func move(_ direction: MoveCommandDirection) {
        guard direction == .left || direction == .right else { return }
        presses = Date().timeIntervalSince(lastMove) < 0.7 ? presses + 1 : 0
        lastMove = Date()
        let step: TimeInterval = presses > 8 ? 120 : presses > 3 ? 30 : 10
        player.skip(by: direction == .left ? -step : step)
    }
}

// MARK: - Audiobook player

struct TVBookPlayer: View {
    @AppStorage(TVPlayer.skipBackKey) private var skipBack = 15.0
    @AppStorage(TVPlayer.skipForwardKey) private var skipForward = 30.0
    private enum Panel { case speed, sleep }
    private enum Spot: Hashable { case play, speed, sleep }

    @Environment(TVPlayer.self) private var player
    @State private var panel: Panel?
    @State private var showChapters = false
    @State private var markedAt: TimeInterval = -1
    @FocusState private var focus: Spot?

    var body: some View {
        ZStack(alignment: .trailing) {
            TVCoverBackground()
            HStack(spacing: 90) {
                TVArtwork(side: 700, radius: 28)
                details
            }
            .padding(.horizontal, 90)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .blur(radius: panel == nil ? 0 : 24)
            .disabled(panel != nil)
            if let panel {
                TVSidePanel {
                    switch panel {
                    case .speed: TVSpeedPanel()
                    case .sleep: TVSleepPanel { close() }
                    }
                }
                .transition(.move(edge: .trailing))
            }
        }
        .animation(.easeOut(duration: 0.25), value: panel)
        .defaultFocus($focus, .play)
        .onExitCommand(perform: exitAction)
        .fullScreenCover(isPresented: $showChapters) { TVChapterList() }
    }

    /// Menu closes an open panel; without one it leaves the player as usual.
    private var exitAction: (() -> Void)? {
        guard panel != nil else { return nil }
        return { close() }
    }

    private func close() {
        let back: Spot = panel == .sleep ? .sleep : .speed
        panel = nil
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            focus = back
        }
    }

    private var eyebrow: String? {
        if let index = player.currentChapterIndex { return "Chapter \(index + 1) of \(player.chapters.count)" }
        if player.items.count > 1 { return "Part \(player.index + 1) of \(player.items.count)" }
        return nil
    }

    private var byline: String {
        guard player.currentChapter != nil else { return player.current?.subtitle ?? "" }
        return [player.current?.title, player.current?.subtitle].compactMap { $0 }.joined(separator: " · ")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let eyebrow { TVEyebrow(text: eyebrow) }
            Text(player.currentChapter?.title ?? player.current?.title ?? "")
                .font(.display(size: 56, .bold))
                .lineLimit(3)
                .minimumScaleFactor(0.6)
            Text(byline).font(.ui(.title3)).foregroundStyle(.white.opacity(0.7)).lineLimit(2)
            TVBookScrubber()
                .padding(.top, 20)
            transport
                .frame(maxWidth: .infinity)
                .focusSection()
            options
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
                .focusSection()
        }
    }

    private var transport: some View {
        HStack(spacing: 34) {
            Button { player.previous() } label: { Image(systemName: "backward.end.fill") }
                .buttonStyle(TVRoundStyle(size: 90))
            Button { player.skip(by: -skipBack) } label: { Image(systemName: "gobackward.\(Int(skipBack))") }
                .buttonStyle(TVRoundStyle(size: 104))
            Button { player.togglePlayPause() } label: { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill") }
                .buttonStyle(TVRoundStyle(size: 140, solid: true))
                .focused($focus, equals: .play)
            Button { player.skip(by: skipForward) } label: { Image(systemName: "goforward.\(Int(skipForward))") }
                .buttonStyle(TVRoundStyle(size: 104))
            Button { player.next() } label: { Image(systemName: "forward.end.fill") }
                .buttonStyle(TVRoundStyle(size: 90))
        }
    }

    private var chapterCount: String {
        if let index = player.currentChapterIndex { return "\(index + 1)/\(player.chapters.count)" }
        return "\(player.index + 1)/\(player.items.count)"
    }

    private var sleepLabel: String {
        if player.sleepAtEnd { return "Chapter end" }
        if let deadline = player.sleepDeadline {
            return "\(max(1, Int((deadline.timeIntervalSinceNow / 60).rounded(.up)))) min"
        }
        return "Off"
    }

    private var options: some View {
        VStack(spacing: 18) {
            HStack(spacing: 20) {
                Button { panel = .speed } label: { pill("Speed", TimeFormat.speed(player.rate)) }
                    .focused($focus, equals: .speed)
                Button { panel = .sleep } label: {
                    TimelineView(.periodic(from: .now, by: 20)) { _ in pill("Sleep", sleepLabel) }
                }
                .focused($focus, equals: .sleep)
                Button { showChapters = true } label: { pill("Chapters", chapterCount) }
                bookmarkButton
            }
            .buttonStyle(TVPillStyle())
            if let origin = player.jumpOrigin {
                Button { player.undoJump() } label: {
                    Label("Back to \(TimeFormat.clock(origin))", systemImage: "arrow.uturn.backward").monospacedDigit()
                }
                .buttonStyle(TVPillStyle())
            }
        }
    }

    @ViewBuilder private var bookmarkButton: some View {
        if let bookID = player.currentBookID {
            let marked = TVBookmarks.shared.list(for: bookID).contains { abs($0.position - markedAt) < 0.5 }
            Button {
                markedAt = player.bookPosition
                TVBookmarks.shared.add(bookID: bookID, position: markedAt,
                                       title: player.currentChapter?.title ?? player.current?.title ?? "Bookmark")
            } label: {
                pill("Bookmark", marked ? "Added" : "Add")
            }
        }
    }

    private func pill(_ name: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(name).opacity(0.65)
            Text(value).monospacedDigit()
        }
    }
}

/// Its own view, so only this part redraws while audio plays.
private struct TVBookScrubber: View {
    @Environment(TVPlayer.self) private var player

    var body: some View {
        let left = player.bookLeft
        TVScrubber(note: left > 60 ? "\(TimeFormat.duration(left)) left in book" : nil)
    }
}

// MARK: - Music, full-screen artwork

struct TVFullPlayer: View {
    private enum Spot: Hashable { case screen, lyrics, equalizer, queue, split, sleep }

    @Binding var split: Bool
    @Environment(TVPlayer.self) private var player
    @State private var hidden = false
    /// Changes with every press, which starts the wait before the controls fade again.
    @State private var activity = 0
    @State private var showQueue = false
    @State private var showLyrics = false
    @State private var showEqualizer = false
    @State private var showSleep = false
    @FocusState private var focus: Spot?

    var body: some View {
        ZStack(alignment: .bottom) {
            backdrop
            if hidden {
                // Nothing to see: the whole screen listens to the remote.
                Button { player.togglePlayPause() } label: { Color.clear }
                    .buttonStyle(TVClearStyle())
                    .focused($focus, equals: .screen)
                    .onMoveCommand { direction in
                        switch direction {
                        case .left: player.previous()
                        case .right: player.next()
                        default: show()
                        }
                    }
                    .ignoresSafeArea()
            } else {
                controls
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: hidden)
        .task(id: activity) {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, player.isPlaying, !showQueue, !showLyrics, !showEqualizer, !showSleep else { return }
            hidden = true
            focus = .screen
        }
        .onChange(of: focus) { _, spot in
            if spot != .screen { activity += 1 }
        }
        .onChange(of: player.isPlaying) { _, playing in
            if playing { activity += 1 } else { show() }
        }
        .onChange(of: player.position) { old, new in
            // A seek on the progress bar counts as a press too.
            if abs(new - old) > 3, !hidden { activity += 1 }
        }
        .onChange(of: showQueue) { activity += 1 }
        .onChange(of: showLyrics) { activity += 1 }
        .onChange(of: showEqualizer) { activity += 1 }
        .onChange(of: showSleep) { activity += 1 }
        .fullScreenCover(isPresented: $showSleep) { TVMusicSleep() }
        .fullScreenCover(isPresented: $showEqualizer) { TVPlayerEqualizer() }
        .fullScreenCover(isPresented: $showQueue) { TVChapterList() }
        .fullScreenCover(isPresented: $showLyrics) { TVLyricsView() }
    }

    private func show() {
        hidden = false
        activity += 1
    }

    /// The whole cover, never cropped: above the controls, and larger once they've faded.
    private var backdrop: some View {
        player.cover.color
            .overlay(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom))
            .overlay(alignment: .top) {
                if let artwork = player.artwork {
                    Image(uiImage: artwork)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .shadow(color: .black.opacity(0.4), radius: 30, y: 18)
                        .padding(.top, 60)
                        .padding(.bottom, hidden ? 60 : 470)
                }
            }
            .ignoresSafeArea()
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 30) {
            TVSongTitle()
            TVScrubber()
            HStack(spacing: 24) {
                Spacer()
                TVFavouriteButton()
                TVShuffleButton()
                TVRepeatButton()
                Button { showLyrics = true } label: { Image(systemName: "quote.bubble") }
                    .focused($focus, equals: .lyrics)
                    .accessibilityLabel("Lyrics")
                Button { showEqualizer = true } label: { Image(systemName: "slider.vertical.3") }
                    .focused($focus, equals: .equalizer)
                    .accessibilityLabel("Equalizer")
                Button { showSleep = true } label: { Image(systemName: player.sleepActive ? "moon.fill" : "moon") }
                    .focused($focus, equals: .sleep)
                    .accessibilityLabel("Sleep timer")
                Button { showQueue = true } label: { Image(systemName: "list.bullet") }
                    .focused($focus, equals: .queue)
                    .accessibilityLabel("Queue")
                Button { split = true } label: { Image(systemName: "rectangle.split.2x1") }
                    .focused($focus, equals: .split)
                    .accessibilityLabel("Show Up Next beside the cover")
            }
            .buttonStyle(TVRoundStyle())
            .focusSection()
        }
        .padding(.horizontal, 90)
        .padding(.bottom, 40)
    }
}

/// A button that shows nothing, even when focused.
struct TVClearStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
    }
}

struct TVSongTitle: View {
    @Environment(TVPlayer.self) private var player

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MarqueeText(player.current?.title ?? "").font(.display(.title, .bold))
            MarqueeText([player.current?.subtitle, player.current?.album].compactMap { $0?.nonEmpty }.joined(separator: " · "))
                .font(.ui(.title3))
                .foregroundStyle(.white.opacity(0.75))
        }
    }
}

struct TVFavouriteButton: View {
    var size: CGFloat = 88
    @Environment(TVPlayer.self) private var player

    var body: some View {
        if let item = player.current {
            Button { player.toggleFavourite() } label: {
                Image(systemName: player.isFavourite(item) ? "heart.fill" : "heart")
            }
            .buttonStyle(TVRoundStyle(size: size))
            .accessibilityLabel("Favourite")
        }
    }
}

struct TVShuffleButton: View {
    var size: CGFloat = 88
    @Environment(TVPlayer.self) private var player

    var body: some View {
        Button { player.toggleShuffle() } label: { Image(systemName: "shuffle") }
            .buttonStyle(TVRoundStyle(size: size, on: player.shuffle))
            .accessibilityLabel("Shuffle")
            .accessibilityValue(player.shuffle ? "On" : "Off")
    }
}

struct TVRepeatButton: View {
    var size: CGFloat = 88
    @Environment(TVPlayer.self) private var player

    var body: some View {
        Button { player.cycleRepeat() } label: { Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat") }
            .buttonStyle(TVRoundStyle(size: size, on: player.repeatMode != .off))
            .accessibilityLabel("Repeat")
            .accessibilityValue(player.repeatMode.rawValue)
    }
}

// MARK: - Music, cover with Up Next

struct TVSplitPlayer: View {
    private enum Side: String, CaseIterable, Identifiable {
        case upNext = "Up Next", lyrics = "Lyrics", history = "History"
        var id: String { rawValue }
    }

    @Binding var split: Bool
    @Environment(TVPlayer.self) private var player
    @State private var side = Side.upNext
    @State private var showEqualizer = false
    @State private var showSleep = false
    @FocusState private var onPlay: Bool

    var body: some View {
        ZStack {
            TVCoverBackground()
            HStack(alignment: .top, spacing: 90) {
                VStack(alignment: .leading, spacing: 22) {
                    TVArtwork(side: 550)
                    TVSongTitle()
                    TVScrubber()
                    HStack(spacing: 22) {
                        TVShuffleButton(size: 80)
                        Button { player.previous() } label: { Image(systemName: "backward.fill") }
                            .buttonStyle(TVRoundStyle(size: 90))
                        Button { player.togglePlayPause() } label: {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        }
                        .buttonStyle(TVRoundStyle(size: 116, solid: true))
                        .focused($onPlay)
                        Button { player.next() } label: { Image(systemName: "forward.fill") }
                            .buttonStyle(TVRoundStyle(size: 90))
                        TVRepeatButton(size: 80)
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(width: 550)
                .focusSection()

                VStack(alignment: .leading, spacing: 24) {
                    HStack(spacing: 18) {
                        ForEach(Side.allCases) { option in
                            Button(option.rawValue) { side = option }
                                .buttonStyle(TVPillStyle(selected: side == option))
                        }
                        Spacer()
                        TVFavouriteButton(size: 76)
                        Button { showEqualizer = true } label: { Image(systemName: "slider.vertical.3") }
                            .buttonStyle(TVRoundStyle(size: 76))
                            .accessibilityLabel("Equalizer")
                        Button { showSleep = true } label: { Image(systemName: player.sleepActive ? "moon.fill" : "moon") }
                            .buttonStyle(TVRoundStyle(size: 76))
                            .accessibilityLabel("Sleep timer")
                        Button { split = false } label: { Image(systemName: "rectangle.inset.filled") }
                            .buttonStyle(TVRoundStyle(size: 76))
                            .accessibilityLabel("Show full-screen artwork")
                    }
                    content
                }
                .focusSection()
            }
            .padding(.horizontal, 90)
            .padding(.top, 50)
        }
        .defaultFocus($onPlay, true)
        .fullScreenCover(isPresented: $showEqualizer) { TVPlayerEqualizer() }
        .fullScreenCover(isPresented: $showSleep) { TVMusicSleep() }
    }

    @ViewBuilder private var content: some View {
        switch side {
        case .lyrics:
            TVLyricsText()
        case .upNext, .history:
            let offsets: [Int] = side == .upNext
                ? Array(player.items.indices.filter { $0 > player.index })
                : Array(player.items.indices.filter { $0 < player.index }.reversed())
            if offsets.isEmpty {
                Text(side == .upNext ? "Nothing after this song." : "Nothing played before this song.")
                    .font(.ui(.title3))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(offsets, id: \.self) { offset in
                            if player.items.indices.contains(offset) { row(offset) }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 60)
                }
            }
        }
    }

    private func row(_ offset: Int) -> some View {
        let item = player.items[offset]
        return Button { player.jump(to: offset) } label: {
            HStack(spacing: 22) {
                TVItemThumb(thumb: item.thumb, side: 68)
                VStack(alignment: .leading, spacing: 2) {
                    LongTitle(text: item.title)
                    Text(item.subtitle).font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(TimeFormat.clock(item.duration)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .buttonStyle(TVRowStyle())
        .contextMenu {
            if offset > player.index {
                Button("Play Next") { player.playNext(item.id) }
                Button("Remove from Queue", role: .destructive) { player.removeFromQueue(item.id) }
            }
        }
    }
}

struct TVItemThumb: View {
    let thumb: String?
    let side: CGFloat
    @Environment(TVModel.self) private var model

    var body: some View {
        TVCover(url: model.imageURL(thumb, size: 256), title: "")
            .frame(width: side, height: side)
    }
}

// MARK: - Chapters and queue

/// Every chapter of the book (or every song of the queue) on one screen, in two columns.
struct TVChapterList: View {
    @Environment(TVPlayer.self) private var player
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Int?

    private var hasChapters: Bool { player.chapters.count > 1 }
    private var isBook: Bool { player.current?.isBook == true }
    private var currentRow: Int { hasChapters ? (player.currentChapterIndex ?? 0) : player.index }
    private var count: Int { hasChapters ? player.chapters.count : player.items.count }

    private var title: String {
        guard isBook else { return "Queue" }
        return (player.items.count > 1 ? player.current?.subtitle : player.current?.title) ?? ""
    }

    private var summary: String {
        if isBook {
            return "\(count) \(hasChapters ? "chapters" : "parts") · \(TimeFormat.duration(player.bookLeft)) left"
        }
        let left = max(0, count - player.index - 1)
        return "\(count) song\(count == 1 ? "" : "s") · \(left) up next"
    }

    var body: some View {
        ZStack {
            TVCoverBackground()
            VStack(alignment: .leading, spacing: 30) {
                HStack(spacing: 30) {
                    TVArtwork(side: 120, radius: 12)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.display(.title2, .bold)).lineLimit(2)
                        Text(summary).font(.ui(.callout)).foregroundStyle(.white.opacity(0.7))
                    }
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 50), GridItem(.flexible())], spacing: 4) {
                            ForEach(0..<count, id: \.self) { offset in
                                row(offset).id(offset)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 20)
                    }
                    .task {
                        proxy.scrollTo(currentRow, anchor: .center)
                        try? await Task.sleep(for: .milliseconds(200))
                        focus = currentRow
                    }
                }
            }
            .padding(.horizontal, 90)
            .padding(.top, 50)
        }
        .onPlayPauseCommand { player.togglePlayPause() }
    }

    @ViewBuilder private func row(_ offset: Int) -> some View {
        let current = offset == currentRow
        if hasChapters, player.chapters.indices.contains(offset) {
            let chapter = player.chapters[offset]
            Button {
                player.seek(to: chapter.start)
                dismiss()
            } label: {
                TVLine(number: "\(offset + 1)", playing: current, done: offset < currentRow,
                       title: chapter.title, trailing: TimeFormat.clock(chapter.duration))
            }
            .buttonStyle(TVRowStyle(current: current))
            .focused($focus, equals: offset)
        } else if player.items.indices.contains(offset) {
            let item = player.items[offset]
            Button {
                if !current { player.jump(to: offset) }
                dismiss()
            } label: {
                TVLine(number: "\(offset + 1)", playing: current, done: offset < currentRow,
                       title: item.title, detail: isBook ? nil : item.subtitle, trailing: TimeFormat.clock(item.duration))
            }
            .buttonStyle(TVRowStyle(current: current))
            .focused($focus, equals: offset)
            .contextMenu {
                if !isBook, offset > player.index {
                    Button("Play Next") { player.playNext(item.id) }
                    Button("Remove from Queue", role: .destructive) { player.removeFromQueue(item.id) }
                }
            }
        }
    }
}

// MARK: - Speed and sleep

/// A panel that comes in from the right, over the blurred player.
struct TVSidePanel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: 16) { content }
                .padding(50)
        }
        .frame(width: 660)
        .frame(maxHeight: .infinity)
        .background {
            Color.black.opacity(0.55).ignoresSafeArea()
        }
        .focusSection()
    }
}

/// Speed in small steps, for this book or for all of them.
struct TVSpeedPanel: View {
    @Environment(TVPlayer.self) private var player
    private let choices: [Float] = [1, 1.2, 1.5, 1.75, 2]

    var body: some View {
        Text("Speed").font(.display(.title2, .bold))
        HStack(spacing: 40) {
            Button { step(-0.05) } label: { Image(systemName: "minus") }
                .buttonStyle(TVRoundStyle(size: 80))
            Text(String(format: "%.2f\u{00D7}", player.rate))
                .font(.display(size: 72, .bold).monospacedDigit())
                .frame(width: 270)
            Button { step(0.05) } label: { Image(systemName: "plus") }
                .buttonStyle(TVRoundStyle(size: 80))
        }
        .padding(.bottom, 20)
        ForEach(choices, id: \.self) { value in
            Button { set(value) } label: {
                HStack {
                    Text(TimeFormat.speed(value))
                    Spacer()
                    if abs(player.rate - value) < 0.01 { Image(systemName: "checkmark") }
                }
            }
            .buttonStyle(TVRowStyle())
        }
        Button { player.setOwnRate(!player.hasOwnRate) } label: {
            HStack {
                Text("Only for this book")
                Spacer()
                Image(systemName: player.hasOwnRate ? "checkmark.circle.fill" : "circle")
            }
        }
        .buttonStyle(TVRowStyle())
        .padding(.top, 20)
        Text(player.hasOwnRate
             ? "Other books keep playing at \(TimeFormat.speed(TVPlayer.generalRate))."
             : "Used for every book without a speed of its own.")
            .font(.ui(.caption))
            .foregroundStyle(.white.opacity(0.7))
    }

    private func step(_ change: Float) { set(player.rate + change) }

    private func set(_ value: Float) {
        let rounded = min(3, max(0.5, (value * 20).rounded() / 20))
        if abs(rounded - player.rate) > 0.001 { player.setRate(rounded) }
    }
}

struct TVSleepPanel: View {
    let done: () -> Void
    @Environment(TVPlayer.self) private var player
    private var choices: [TVSleepOption] {
        player.current?.isBook == false
            ? [.minutes(5), .minutes(15), .minutes(30), .minutes(45), .minutes(60)]
            : [.minutes(15), .minutes(30), .minutes(45), .minutes(60), .endOfChapter]
    }

    var body: some View {
        Text("Sleep Timer").font(.display(.title2, .bold)).padding(.bottom, 20)
        row("Off", checked: !player.sleepActive) { player.setSleep(nil) }
        ForEach(choices, id: \.self) { option in
            row(option.label, checked: option == .endOfChapter && player.sleepAtEnd) { player.setSleep(option) }
        }
        if let deadline = player.sleepDeadline {
            Text("Pauses in \(Text(deadline, style: .relative))")
                .font(.ui(.caption))
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    private func row(_ title: String, checked: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            done()
        } label: {
            HStack {
                Text(title)
                Spacer()
                if checked { Image(systemName: "checkmark") }
            }
        }
        .buttonStyle(TVRowStyle())
    }
}

/// The sleep timer over the music players.
struct TVMusicSleep: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .trailing) {
            TVCoverBackground()
            TVSidePanel { TVSleepPanel { dismiss() } }
        }
    }
}

// MARK: - Lyrics

struct TVLyricsView: View {
    @Environment(TVPlayer.self) private var player

    var body: some View {
        ZStack {
            TVCoverBackground()
            TVLyricsText()
                .padding(.horizontal, 180)
        }
        .onPlayPauseCommand { player.togglePlayPause() }
    }
}

struct TVLyricsText: View {
    @Environment(TVPlayer.self) private var player

    var body: some View {
        if let lyrics = player.lyrics {
            let active: Int? = lyrics.isSynced
                ? lyrics.lines.lastIndex(where: { ($0.time ?? .infinity) <= player.position + 0.2 })
                : nil
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { offset, line in
                            Text(line.text.isEmpty ? " " : line.text)
                                .font(.display(.title2, offset == active ? .bold : .regular))
                                .foregroundStyle(!lyrics.isSynced || offset == active ? Color.white : Color.white.opacity(0.45))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                // Lyrics without times are scrolled by hand.
                                .focusable(!lyrics.isSynced)
                                .id(offset)
                        }
                    }
                    .padding(.vertical, 60)
                }
                .onChange(of: active) { _, value in
                    if let value { withAnimation { proxy.scrollTo(value, anchor: .center) } }
                }
                .task {
                    if let active { proxy.scrollTo(active, anchor: .center) }
                }
            }
        } else {
            ContentUnavailableView("No lyrics", systemImage: "quote.bubble",
                                   description: Text("Lyrics show up when the song's file has them, or when looking them up online is on in Settings › Music."))
        }
    }
}

// MARK: - What's playing, on the main menus

struct TVNowBar: View {
    @AppStorage(TVPlayer.skipBackKey) private var skipBack = 15.0
    @AppStorage(TVPlayer.skipForwardKey) private var skipForward = 30.0
    @Environment(TVPlayer.self) private var player

    var body: some View {
        if let current = player.current {
            HStack(spacing: 22) {
                Button { player.showsNowPlaying = true } label: {
                    HStack(spacing: 24) {
                        TVItemThumb(thumb: current.thumb, side: 76)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(player.currentChapter?.title ?? current.title).font(.ui(.callout, .bold)).lineLimit(1)
                            Text(player.currentChapter != nil ? current.title : current.subtitle)
                                .font(.ui(.caption)).opacity(0.7).lineLimit(1)
                            TVNowBarProgress()
                        }
                    }
                }
                .buttonStyle(TVRowStyle())
                .frame(width: 800)
                Button { player.skip(by: -skipBack) } label: { Image(systemName: "gobackward.\(Int(skipBack))") }
                    .buttonStyle(TVRoundStyle(size: 72))
                Button { player.togglePlayPause() } label: { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill") }
                    .buttonStyle(TVRoundStyle(size: 76, solid: true))
                Button { player.skip(by: skipForward) } label: { Image(systemName: "goforward.\(Int(skipForward))") }
                    .buttonStyle(TVRoundStyle(size: 72))
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 34, style: .continuous))
            .focusSection()
        }
    }
}

/// Its own view, so only this part redraws while audio plays.
private struct TVNowBarProgress: View {
    @Environment(TVPlayer.self) private var player

    var body: some View {
        TVBar(fraction: player.position / max(player.duration, 1), height: 6)
    }
}
