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
            // The narrow pill keeps only play, so the title has room, unless the setting says otherwise.
            if showSkips {
                Button { player.skipBackward() } label: {
                    Image(systemName: "gobackward.\(Int(PlayerEngine.skipBackInterval))")
                }
                .buttonStyle(.plain)
            }
            Button(action: toggle) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 28)
            }
            .buttonStyle(.plain)
            if showSkips {
                Button { player.skipForward() } label: {
                    Image(systemName: "goforward.\(Int(PlayerEngine.skipForwardInterval))")
                }
                .buttonStyle(.plain)
            }
        }
        .font(.ui(.title3))
        .padding(.horizontal, 14)
        .contentShape(Rectangle())
        .onTapGesture {
            if player.book == nil { Task { await player.start(book, model: model) } }
            onOpen()
        }
    }
}

struct PlayerView: View {
    @Environment(PlayerEngine.self) private var player
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var showChapters = false
    @State private var showEditor = false
    @State private var bookmarkSaved = false

    var body: some View {
        ZStack {
            ArtworkBackdrop(url: model.imageURL(player.book?.thumb, size: 300), dim: 0.5)
            if let book = player.book {
                content(book)
            }
        }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .onChange(of: player.book == nil) { _, isEmpty in
            if isEmpty { dismiss() }
        }
        .sheet(isPresented: $showChapters) { ChaptersAndBookmarksView() }
        .sensoryFeedback(.success, trigger: bookmarkSaved)
    }

    private func content(_ book: Book) -> some View {
        VStack(spacing: 0) {
            topBar(book)
            Spacer(minLength: 16)
            CoverView(url: model.imageURL(book.thumb, size: 1024), title: book.title, cornerRadius: 16)
                .shadow(color: .black.opacity(0.5), radius: 30, y: 18)
                .scaleEffect(player.isPlaying ? 1 : 0.9)
                .animation(.spring(response: 0.45, dampingFraction: 0.75), value: player.isPlaying)
                .padding(.horizontal, 30)
                .onTapGesture { showChapters = true }
            Spacer(minLength: 20)
            titles(book)
            PlayerScrubber().padding(.top, 18)
            transport.padding(.top, 22)
            Spacer(minLength: 20)
            bottomBar
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 8)
    }

    private func topBar(_ book: Book) -> some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.ui(.headline)).frame(width: 40, height: 40)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            Spacer()
            VStack(spacing: 2) {
                Text("PLAYING FROM").font(.ui(.caption2, .semibold)).foregroundStyle(.white.opacity(0.6))
                Text(model.libraryTitle ?? "Library").font(.ui(.caption, .semibold)).lineLimit(1)
            }
            Spacer()
            Menu {
                Button { showEditor = true } label: { Label("Edit Book", systemImage: "pencil") }
                Button { addBookmark() } label: { Label("Add Bookmark", systemImage: "bookmark") }
                Button { Task { await model.setFinished(book, finished: true) } } label: {
                    Label("Mark as Finished", systemImage: "checkmark.circle")
                }
                Divider()
                Button(role: .destructive) { player.stop() } label: { Label("Stop Playback", systemImage: "stop.fill") }
            } label: {
                Image(systemName: "ellipsis").font(.ui(.headline)).frame(width: 40, height: 40)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
        }
        .padding(.top, 8)
        .sheet(isPresented: $showEditor) { BookEditorLoader(book: book) }
    }

    private func titles(_ book: Book) -> some View {
        VStack(spacing: 6) {
            Text(player.currentChapter?.title ?? book.title)
                .font(.display(.title2, .bold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text("\(book.title) · \(book.author)")
                .font(.ui(.subheadline))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private var transport: some View {
        HStack {
            Button { player.previousChapter() } label: { Image(systemName: "backward.end.fill").font(.ui(.title2)) }
            Spacer()
            Button { player.skipBackward() } label: {
                Image(systemName: "gobackward.\(Int(PlayerEngine.skipBackInterval))").font(.system(size: 30))
            }
            Spacer()
            Button { player.togglePlayPause() } label: {
                ZStack {
                    if player.isBuffering && player.isPlaying {
                        ProgressView().tint(.white).controlSize(.large)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 38))
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 86, height: 86)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            Spacer()
            Button { player.skipForward() } label: {
                Image(systemName: "goforward.\(Int(PlayerEngine.skipForwardInterval))").font(.system(size: 30))
            }
            Spacer()
            Button { player.nextChapter() } label: { Image(systemName: "forward.end.fill").font(.ui(.title2)) }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
    }

    private var bottomBar: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                speedMenu
                sleepMenu
                AirPlayButton()
                    .frame(width: 48, height: 44)
                    .glassEffect(.regular.interactive(), in: Capsule())
                Button { addBookmark() } label: {
                    Image(systemName: "bookmark").frame(width: 48, height: 44)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Capsule())
                Button { showChapters = true } label: {
                    Image(systemName: "list.bullet").frame(width: 48, height: 44)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Capsule())
            }
        }
        .font(.ui(.headline))
    }

    private var speedMenu: some View {
        Menu {
            ForEach([0.75, 0.9, 1.0, 1.1, 1.2, 1.25, 1.3, 1.4, 1.5, 1.75, 2.0, 2.5, 3.0], id: \.self) { value in
                Button {
                    player.setRate(Float(value))
                } label: {
                    if abs(Double(player.rate) - value) < 0.01 {
                        Label(TimeFormat.speed(Float(value)), systemImage: "checkmark")
                    } else {
                        Text(TimeFormat.speed(Float(value)))
                    }
                }
            }
        } label: {
            Text(TimeFormat.speed(player.rate))
                .font(.ui(.headline).monospacedDigit())
                .frame(minWidth: 48, minHeight: 44)
                .padding(.horizontal, 4)
                .glassEffect(.regular.interactive(), in: Capsule())
        }
    }

    private var sleepMenu: some View {
        Menu {
            if player.sleepMode != nil {
                Button(role: .destructive) { player.setSleepTimer(nil) } label: { Label("Turn Off Timer", systemImage: "moon.zzz") }
            }
            Button { player.setSleepTimer(.endOfChapter) } label: { Label("End of Chapter", systemImage: "text.badge.checkmark") }
            ForEach([5, 10, 15, 30, 45, 60, 90], id: \.self) { minutes in
                Button("\(minutes) minutes") { player.setSleepTimer(.minutes(minutes)) }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: player.sleepMode == nil ? "moon" : "moon.fill")
                if let remaining = player.sleepRemaining {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(TimeFormat.clock(player.sleepRemaining ?? remaining))
                            .font(.ui(.caption).monospacedDigit())
                    }
                }
            }
            .frame(minWidth: 48, minHeight: 44)
            .padding(.horizontal, 4)
            .glassEffect(.regular.interactive(), in: Capsule())
        }
    }

    private func addBookmark() {
        guard let book = player.book else { return }
        model.bookmarks.add(
            Bookmark(position: player.position, chapterTitle: player.currentChapter?.title, note: ""),
            for: model.key(book.id)
        )
        bookmarkSaved.toggle()
    }
}

/// Chapter-relative scrubber, like a real audiobook player. Its own view, so the half-second position updates
/// redraw only this part and not the whole player (cover, menus and glass buttons).
private struct PlayerScrubber: View {
    @Environment(PlayerEngine.self) private var player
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
                    Capsule().fill(.white).frame(width: max(0, proxy.size.width * fraction))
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
    @State private var mode: Mode = .chapters
    @State private var editing: Bookmark?

    var body: some View {
        NavigationStack {
            Group {
                switch mode {
                case .chapters: chapterList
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
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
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

    private var chapterList: some View {
        ScrollViewReader { proxy in
            List(player.chapters) { chapter in
                Button {
                    player.jump(to: chapter)
                    dismiss()
                } label: {
                    HStack {
                        Text(chapter.title)
                            .fontWeight(chapter.id == player.currentChapter?.id ? .semibold : .regular)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 20)
                        Text(TimeFormat.clock(chapter.duration))
                            .font(.ui(.subheadline).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(chapter.id == player.currentChapter?.id ? Color.accentColor : Color.primary)
                }
                .id(chapter.id)
            }
            .listStyle(.plain)
            .onAppear {
                if let id = player.currentChapter?.id { proxy.scrollTo(id, anchor: .center) }
            }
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
