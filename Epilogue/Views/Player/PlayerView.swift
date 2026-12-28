import SwiftUI

struct MiniPlayerView: View {
    let onOpen: () -> Void
    @Environment(PlayerEngine.self) private var player
    @Environment(AppModel.self) private var model
    /// Inline is the narrow pill beside the tab button, shown once the page has been scrolled.
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @AppStorage("player.miniSkips") private var miniSkips = false
    private var showSkips: Bool { miniSkips || placement != .inline }

    var body: some View {
        if let book = player.book {
            pill(book, playing: player.isPlaying, chapter: player.currentChapter?.title) {
                player.togglePlayPause()
            }
        } else if let last = model.continueListening.first {
            // Nothing is loaded yet: offer the audiobook you listened to last.
            pill(last, playing: false, chapter: nil) {
                Task { await player.start(last, model: model) }
            }
        } else {
            HStack(spacing: 8) {
                Image(systemName: "headphones")
                Text("Not Playing")
            }
            .font(.ui(.subheadline))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
        }
    }

    private func pill(_ book: Book, playing: Bool, chapter: String?, toggle: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            CoverView(url: model.imageURL(book.thumb, size: 120), title: book.title, cornerRadius: 6)
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                MarqueeText(book.title)
                    .font(.display(.callout, .bold))
                Text(chapter ?? book.author)
                    .font(.ui(.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens the player")
            .accessibilityAction { open(book) }
            // The narrow pill keeps only play, so the title has room, unless the setting says otherwise.
            if showSkips {
                Button { player.skipBackward() } label: {
                    Image(systemName: "gobackward.\(Int(PlayerEngine.skipBackInterval))")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back \(Int(PlayerEngine.skipBackInterval)) seconds")
            }
            Button(action: toggle) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playing ? "Pause" : "Play")
            if showSkips {
                Button { player.skipForward() } label: {
                    Image(systemName: "goforward.\(Int(PlayerEngine.skipForwardInterval))")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Forward \(Int(PlayerEngine.skipForwardInterval)) seconds")
            }
        }
        .font(.ui(.title3))
        .padding(.horizontal, 14)
        .contentShape(Rectangle())
        .onTapGesture { open(book) }
    }

    private func open(_ book: Book) {
        if player.book == nil { Task { await player.start(book, model: model) } }
        onOpen()
    }
}

struct PlayerView: View {
    @Environment(PlayerEngine.self) private var player
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var showChapters = false
    @State private var showEditor = false
    @State private var showReaderOptions = false
    /// The Read side of the Listen / Read switch.
    @State private var reading: Bool
    @AppStorage(ReaderTab.key) private var readerTab = ReaderTab.book
    @AppStorage("read.theme") private var theme = ReaderTheme.paper

    init(startReading: Bool = false) {
        _reading = State(initialValue: startReading)
    }

    private var showsPage: Bool { reading && readerTab == .book && ReadAlong.shared.ebook != nil }

    var body: some View {
        ZStack {
            if let book = player.book {
                if reading { readContent(book) } else { content(book) }
            } else {
                opening
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .coverColored(model.imageURL(player.book?.thumb, size: 300))
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .onChange(of: player.book == nil) { _, isEmpty in
            if isEmpty { dismiss() }
        }
        .sheet(isPresented: $showChapters) { ChaptersAndBookmarksView() }
        .sheet(isPresented: $showReaderOptions) { ReaderOptionsView() }
    }

    private func readContent(_ book: Book) -> some View {
        VStack(spacing: 0) {
            topBar(book)
                .padding(.horizontal, 22)
                .foregroundStyle(showsPage ? theme.text : .white)
            ReaderView(book: book)
        }
        .background { pageBackground }
        .environment(\.colorScheme, showsPage && theme.isLight ? .light : .dark)
    }

    /// The ebook brings its own page colour; otherwise the cover's colour shows through.
    @ViewBuilder private var pageBackground: some View {
        if showsPage { PageColor(theme: theme) }
    }

    /// While a book is being opened, so there is always a way out.
    private var opening: some View {
        VStack {
            HStack {
                closeButton
                Spacer()
            }
            Spacer()
            ProgressView("Opening your book…").tint(.white).font(.ui(.subheadline))
            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.top, 8)
        .task {
            // It couldn't be opened: once the explanation is closed, there's nothing to show here.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if player.book == nil, !player.isLoading, model.errorMessage == nil { dismiss(); return }
            }
        }
    }

    private func content(_ book: Book) -> some View {
        VStack(spacing: 0) {
            topBar(book)
            Spacer(minLength: 12)
            CoverView(url: model.imageURL(book.thumb, size: 1024), title: book.title, cornerRadius: 16)
                .shadow(color: .black.opacity(0.5), radius: 30, y: 18)
                .scaleEffect(player.isPlaying ? 1 : 0.9)
                .animation(.spring(response: 0.45, dampingFraction: 0.75), value: player.isPlaying)
                .frame(maxWidth: 520)
                .padding(.horizontal, 30)
                .onTapGesture { showChapters = true }
                .accessibilityHidden(true)      // the Chapters button does the same
            Spacer(minLength: 14)
            PlayerTitles(book: book)
            JumpBackPill().padding(.top, 10)
            PlayerScrubber().padding(.top, 6)
            PlayerTransport().padding(.top, 18)
            Spacer(minLength: 16)
            PlayerButtons { showChapters = true }
        }
        .frame(maxWidth: 640)
        .padding(.horizontal, 22)
        .padding(.bottom, 8)
    }

    private var closeButton: some View {
        Button { dismiss() } label: {
            Image(systemName: "chevron.down").font(.ui(.headline)).frame(width: 40, height: 40)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel("Close player")
    }

    private func topBar(_ book: Book) -> some View {
        HStack {
            closeButton
            Spacer()
            listenOrRead
            Spacer()
            if reading {
                Button { showReaderOptions = true } label: {
                    Text("Aa").font(.ui(.headline)).frame(width: 40, height: 40)
                        .glassEffect(.regular.interactive(), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Reading options")
            } else {
                moreMenu(book)
            }
        }
        .padding(.top, 8)
        .sheet(isPresented: $showEditor) { BookEditorLoader(book: book) }
    }

    private var listenOrRead: some View {
        HStack(spacing: 0) {
            side("Listen", symbol: "headphones", isOn: !reading) { reading = false }
            side("Read", symbol: "book", isOn: reading) { reading = true }
        }
        .padding(3)
        .background(Color.primary.opacity(0.12), in: Capsule())
    }

    private func side(_ name: String, symbol: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(name, systemImage: symbol)
                .font(.ui(.subheadline, .semibold))
                .foregroundStyle(isOn ? Color(.systemBackground) : Color.primary)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(isOn ? Color.primary : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func moreMenu(_ book: Book) -> some View {
            Menu {
                Button { showEditor = true } label: { Label("Edit Book", systemImage: "pencil") }
                Button { Task { await model.setFinished(book, finished: true) } } label: {
                    Label("Mark as Finished", systemImage: "checkmark.circle")
                }
                Divider()
                Button(role: .destructive) { player.stop() } label: { Label("Stop Playback", systemImage: "stop.fill") }
            } label: {
                Image(systemName: "ellipsis").font(.ui(.headline)).frame(width: 40, height: 40)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .accessibilityLabel("More")
    }
}

/// The page colour behind the whole player while an ebook is shown.
private struct PageColor: View {
    let theme: ReaderTheme
    @Environment(\.coverBase) private var cover

    var body: some View {
        theme.background(cover: cover).ignoresSafeArea()
    }
}

// MARK: - Parts of the player (also used beside the pages on iPad)

struct PlayerTitles: View {
    let book: Book
    @Environment(PlayerEngine.self) private var player

    var body: some View {
        VStack(spacing: 6) {
            Text(player.currentChapter?.title ?? book.title)
                .font(.display(.title2, .bold))
                .lineLimit(3)
                .multilineTextAlignment(.center)
            Text("\(book.title) · \(book.author)")
                .font(.ui(.subheadline))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// "Back to 3:12:40": undoes a jump. Shows up after one and goes away by itself.
struct JumpBackPill: View {
    @Environment(PlayerEngine.self) private var player
    @Environment(\.coverAccent) private var accent

    var body: some View {
        ZStack {
            if let origin = player.jumpOrigin {
                Button { player.undoJump() } label: {
                    Label("Back to \(TimeFormat.clock(origin))", systemImage: "arrow.uturn.backward")
                        .font(.ui(.subheadline, .semibold).monospacedDigit())
                        .foregroundStyle(accent)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Capsule())
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        // Always the same height, so nothing moves under your finger.
        .frame(height: 36)
        .animation(.smooth(duration: 0.25), value: player.jumpOrigin == nil)
    }
}

struct PlayerTransport: View {
    var isSmall = false
    @Environment(PlayerEngine.self) private var player
    // Read here, so the numbers follow the settings.
    @AppStorage("player.skipBack") private var skipBack: Double = 15
    @AppStorage("player.skipForward") private var skipForward: Double = 30

    var body: some View {
        let side: CGFloat = isSmall ? 64 : 86
        HStack {
            Button { player.previousChapter() } label: { Image(systemName: "backward.end.fill").font(.ui(.title2)) }
                .accessibilityLabel("Previous chapter")
            Spacer()
            Button { player.skipBackward() } label: {
                Image(systemName: "gobackward.\(Int(skipBack))").font(.system(size: isSmall ? 25 : 30))
            }
            .accessibilityLabel("Back \(Int(skipBack)) seconds")
            Spacer()
            Button { player.togglePlayPause() } label: {
                ZStack {
                    if player.isBuffering && player.isPlaying {
                        ProgressView().tint(.white).controlSize(.large)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: isSmall ? 28 : 38))
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: side, height: side)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Spacer()
            Button { player.skipForward() } label: {
                Image(systemName: "goforward.\(Int(skipForward))").font(.system(size: isSmall ? 25 : 30))
            }
            .accessibilityLabel("Forward \(Int(skipForward)) seconds")
            Spacer()
            Button { player.nextChapter() } label: { Image(systemName: "forward.end.fill").font(.ui(.title2)) }
                .accessibilityLabel("Next chapter")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
    }
}

/// Speed, sleep timer, AirPlay, bookmark and chapters, each with its name underneath.
struct PlayerButtons: View {
    /// Nil leaves the Chapters button out (where the chapters are already on screen).
    var onChapters: (() -> Void)?
    @Environment(PlayerEngine.self) private var player
    @Environment(AppModel.self) private var model
    @State private var showSpeed = false
    @State private var bookmarkSaved = false
    @State private var showsSaved = false

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                labelled("Speed") {
                    Button { showSpeed = true } label: {
                        capsule { Text(TimeFormat.speed(player.rate)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7) }
                    }
                    .accessibilityLabel("Speed")
                    .accessibilityValue(TimeFormat.speed(player.rate))
                }
                labelled("Timer") { SleepTimerButton() }
                labelled("AirPlay") {
                    AirPlayButton()
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .glassEffect(.regular.interactive(), in: Capsule())
                        .accessibilityLabel("AirPlay")
                }
                labelled(showsSaved ? "Saved" : "Bookmark") {
                    Button(action: addBookmark) {
                        capsule { Image(systemName: showsSaved ? "bookmark.fill" : "bookmark").contentTransition(.symbolEffect(.replace)) }
                    }
                    .accessibilityLabel("Add bookmark")
                }
                if let onChapters {
                    labelled("Chapters") {
                        Button(action: onChapters) { capsule { Image(systemName: "list.bullet") } }
                            .accessibilityLabel("Chapters and bookmarks")
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .font(.ui(.headline))
        .sensoryFeedback(.success, trigger: bookmarkSaved)
        .sheet(isPresented: $showSpeed) { SpeedSheet() }
    }

    private func labelled<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 6) {
            content()
            Text(name)
                .font(.ui(.caption2))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }

    private func capsule<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content().playerCapsule()
    }

    private func addBookmark() {
        guard let book = player.book else { return }
        model.bookmarks.add(
            Bookmark(position: player.position, chapterTitle: player.currentChapter?.title, note: ""),
            for: model.key(book.id)
        )
        bookmarkSaved.toggle()
        showsSaved = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            showsSaved = false
        }
    }
}

extension View {
    /// The glass capsule of the buttons under the player.
    func playerCapsule() -> some View {
        padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .contentShape(Capsule())
            .glassEffect(.regular.interactive(), in: Capsule())
    }
}

struct SleepTimerButton: View {
    @Environment(PlayerEngine.self) private var player

    var body: some View {
        Menu {
            if player.sleepMode != nil {
                Button(role: .destructive) { player.setSleepTimer(nil) } label: { Label("Turn Off Timer", systemImage: "moon.zzz") }
                Button { player.addSleepTime(minutes: 15) } label: {
                    Label(player.sleepDeadline == nil ? "One More Chapter" : "15 More Minutes", systemImage: "plus")
                }
                Divider()
            }
            Button { player.setSleepTimer(.endOfChapter) } label: { Label("End of Chapter", systemImage: "text.badge.checkmark") }
            ForEach([5, 10, 15, 30, 45, 60, 90], id: \.self) { minutes in
                Button("\(minutes) minutes") { player.setSleepTimer(.minutes(minutes)) }
            }
        } label: {
            label.playerCapsule()
        }
        .accessibilityLabel("Sleep timer")
        .accessibilityValue(player.sleepMode == nil ? "Off" : "On")
    }

    @ViewBuilder private var label: some View {
        if let remaining = player.sleepRemaining {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(TimeFormat.clock(player.sleepRemaining ?? remaining))
                    .font(.ui(.caption, .semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        } else {
            Image(systemName: player.sleepMode == nil ? "moon" : "moon.fill")
        }
    }
}

/// Speed in small steps, for this book or for all of them.
struct SpeedSheet: View {
    @Environment(PlayerEngine.self) private var player
    private let choices: [Float] = [1, 1.2, 1.5, 1.75, 2]

    var body: some View {
        VStack(spacing: 20) {
            Text("Speed").font(.display(.title3, .bold))
            Text(String(format: "%.2f\u{00D7}", player.rate))
                .font(.display(size: 52, .bold).monospacedDigit())
                .contentTransition(.numericText())
                .accessibilityLabel("Speed \(TimeFormat.speed(player.rate))")
            HStack(spacing: 14) {
                step("minus", -0.05, "Slower")
                Slider(value: Binding(get: { Double(player.rate) }, set: { set(Float($0)) }), in: 0.5...3)
                    .accessibilityLabel("Speed")
                    .accessibilityValue(TimeFormat.speed(player.rate))
                step("plus", 0.05, "Faster")
            }
            HStack(spacing: 8) {
                ForEach(choices, id: \.self) { value in
                    let selected = abs(player.rate - value) < 0.01
                    Button { set(value) } label: {
                        Text(TimeFormat.speed(value))
                            .font(.ui(.subheadline, .semibold).monospacedDigit())
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(selected ? Color.accentColor : Color.secondary.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Only for this book", isOn: Binding(get: { player.hasOwnRate }, set: { player.setOwnRate($0) }))
                    .font(.ui(.body))
                Text(note)
                    .font(.ui(.footnote))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.top, 26)
        .presentationDetents([.height(430)])
        .presentationDragIndicator(.visible)
    }

    private var note: String {
        let left = max(0, player.duration - player.position)
        let others = player.hasOwnRate
            ? "Other books keep playing at \(TimeFormat.speed(PlayerEngine.generalRate))."
            : "Used for every book without a speed of its own."
        guard left > 60, abs(player.rate - 1) > 0.01 else { return others }
        return others + " \(TimeFormat.duration(left)) left becomes \(TimeFormat.duration(left / Double(player.rate)))."
    }

    private func set(_ value: Float) {
        let rounded = min(3, max(0.5, (value * 20).rounded() / 20))
        if abs(rounded - player.rate) > 0.001 { player.setRate(rounded) }
    }

    private func step(_ symbol: String, _ change: Float, _ name: String) -> some View {
        Button { set(player.rate + change) } label: {
            Image(systemName: symbol).font(.ui(.headline)).frame(width: 40, height: 40)
                .background(Color.secondary.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(name)
    }
}

/// Chapter-relative scrubber, like a real audiobook player. Its own view, so the half-second position updates
/// redraw only this part and not the whole player (cover, menus and glass buttons).
struct PlayerScrubber: View {
    @Environment(PlayerEngine.self) private var player
    @Environment(\.coverAccent) private var accent
    @State private var scrubFraction: Double?

    private var chapterStart: TimeInterval { player.currentChapter?.start ?? 0 }
    private var chapterDuration: TimeInterval { max(1, player.currentChapter?.duration ?? player.duration) }

    var body: some View {
        let liveFraction = min(1, max(0, (player.position - chapterStart) / chapterDuration))
        let fraction = scrubFraction ?? liveFraction
        let elapsed = fraction * chapterDuration
        VStack(spacing: 8) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(accent).frame(width: max(0, proxy.size.width * fraction))
                }
                .frame(height: scrubFraction == nil ? 6 : 12)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            scrubFraction = min(1, max(0, value.location.x / proxy.size.width))
                        }
                        .onEnded { value in
                            let target = min(1, max(0, value.location.x / proxy.size.width))
                            player.seek(to: chapterStart + target * chapterDuration)
                            scrubFraction = nil
                        }
                )
                .animation(.smooth(duration: 0.2), value: scrubFraction == nil)
            }
            .frame(height: 20)
            .accessibilityElement()
            .accessibilityLabel(player.chapters.count > 1 ? "Position in chapter" : "Position in book")
            .accessibilityValue("\(TimeFormat.clock(elapsed)) of \(TimeFormat.clock(chapterDuration))")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: player.skipForward()
                case .decrement: player.skipBackward()
                @unknown default: break
                }
            }

            HStack {
                Text(TimeFormat.clock(elapsed))
                Spacer()
                if let index = player.currentChapterIndex, player.chapters.count > 1 {
                    Text("Chapter \(index + 1) of \(player.chapters.count)")
                }
                Spacer()
                Text("-" + TimeFormat.clock(chapterDuration - elapsed))
            }
            .font(.ui(.caption).monospacedDigit())
            .foregroundStyle(.white.opacity(0.7))
            .accessibilityElement(children: .combine)

            Text("\(TimeFormat.duration(player.remainingAtRate)) left in book")
                .font(.ui(.caption2))
                .foregroundStyle(.white.opacity(0.55))
        }
    }
}

/// Loads a book's tracks before opening the editor from the player.
struct BookEditorLoader: View {
    let book: Book
    @Environment(AppModel.self) private var model
    @State private var tracks: [PlexMetadata]?

    var body: some View {
        Group {
            if let tracks {
                MetadataEditorView(book: model.book(book.id) ?? book, tracks: tracks)
            } else {
                ProgressView()
            }
        }
        .task {
            await model.reloadBook(book.id)
            tracks = (try? await model.tracks(for: book)) ?? []
        }
    }
}

struct ChaptersAndBookmarksView: View {
    enum Mode: String, CaseIterable { case chapters = "Chapters", bookmarks = "Bookmarks" }

    @Environment(PlayerEngine.self) private var player
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var mode: Mode = .chapters
    @State private var editing: Bookmark?

    var body: some View {
        NavigationStack {
            Group {
                switch mode {
                case .chapters: PlayerChapterList { dismiss() }
                case .bookmarks: bookmarkList
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                }
                if mode == .bookmarks, let book = player.book {
                    ToolbarItem(placement: .topBarLeading) { BookmarkShareButton(book: book) }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .alert("Bookmark note", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("Note", text: Binding(
                get: { editing?.note ?? "" },
                set: { editing?.note = $0 }
            ))
            Button("Save") {
                if let editing, let book = player.book { model.bookmarks.update(editing, for: model.key(book.id)) }
                editing = nil
            }
            Button("Cancel", role: .cancel) { editing = nil }
        }
    }

    private var bookmarkList: some View {
        let key = player.book.map { model.key($0.id) } ?? ""
        let items = model.bookmarks.list(for: key)
        return List {
            ForEach(items) { bookmark in
                Button {
                    player.seek(to: bookmark.position, play: true)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(TimeFormat.clock(bookmark.position)).font(.ui(.headline).monospacedDigit())
                            if let chapter = bookmark.chapterTitle {
                                Text(chapter).font(.ui(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        if let note = bookmark.note.nonEmpty { Text(note).font(.ui(.subheadline)) }
                        Text(bookmark.createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.ui(.caption))
                            .foregroundStyle(.tertiary)
                    }
                }
                .foregroundStyle(.primary)
                .swipeActions {
                    Button(role: .destructive) { model.bookmarks.delete(bookmark.id, for: key) } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    Button { editing = bookmark } label: { Label("Note", systemImage: "square.and.pencil") }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if items.isEmpty {
                ContentUnavailableView("No bookmarks", systemImage: "bookmark", description: Text("Tap the bookmark button in the player to save your place."))
            }
        }
    }
}

/// The chapters of the book that's playing; the current one is highlighted and in view.
struct PlayerChapterList: View {
    var onPick: () -> Void = {}
    @Environment(PlayerEngine.self) private var player

    var body: some View {
        let current = player.currentChapter?.id
        ScrollViewReader { proxy in
            List(player.chapters) { chapter in
                let isCurrent = chapter.id == current
                Button {
                    player.jump(to: chapter)
                    onPick()
                } label: {
                    HStack {
                        Text(chapter.title)
                            .fontWeight(isCurrent ? .semibold : .regular)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 20)
                        Text(TimeFormat.clock(chapter.duration))
                            .font(.ui(.subheadline).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                }
                .listRowBackground(Color.clear)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .id(chapter.id)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
            .onChange(of: current) { _, new in
                if let new { withAnimation { proxy.scrollTo(new, anchor: .center) } }
            }
        }
    }
}
