import SwiftUI

struct TVRootView: View {
    @Environment(TVModel.self) private var model

    var body: some View {
        Group {
            switch model.phase {
            case .launching:
                ProgressView().controlSize(.large)
            case .signedOut:
                TVSignInView()
            case .choosingServer:
                TVServerPicker()
            case .choosingLibraries:
                TVLibraryPicker()
            case .ready:
                TVMainView()
            }
        }
        // Text without a style of its own; nil keeps Apple's font.
        .environment(\.font, TypefaceSetting.shared.choice.isForAllText ? Font.ui(.body) : nil)
    }
}

// MARK: - Setup

struct TVSignInView: View {
    @Environment(TVModel.self) private var model

    var body: some View {
        VStack(spacing: 36) {
            Text("Sign in to Plex").font(.display(size: 64, .bold))
            Text("On your phone or computer, go to")
                .font(.ui(.title2)).foregroundStyle(.secondary)
            Text("plex.tv/link").font(.system(size: 54, weight: .semibold))
            Text("and enter this code").font(.ui(.title2)).foregroundStyle(.secondary)
            if let code = model.pinCode {
                Text(code)
                    .font(.system(size: 120, weight: .heavy, design: .monospaced))
                    .tracking(18)
                    .padding(.horizontal, 60).padding(.vertical, 24)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 28))
                ProgressView("Waiting for you to sign in…")
            } else if let message = model.errorMessage {
                Text(message).foregroundStyle(.red)
                Button("Try Again") { Task { await model.beginSignIn() } }
            } else {
                ProgressView()
            }
        }
        .padding(60)
    }
}

struct TVServerPicker: View {
    @Environment(TVModel.self) private var model

    var body: some View {
        List {
            Section {
                ForEach(model.servers) { resource in
                    Button { Task { await model.choose(resource) } } label: {
                        HStack {
                            Text(resource.name)
                            Spacer()
                            if resource.owned { Text("Yours").foregroundStyle(.secondary) }
                        }
                    }
                }
            } header: {
                Text("Choose your Plex server")
            } footer: {
                if let message = model.errorMessage { Text(message).foregroundStyle(.red) }
            }
            Section {
                Button("Sign Out", role: .destructive) { model.signOut() }
            }
        }
        .overlay { if model.isLoading { ProgressView().controlSize(.large) } }
    }
}

struct TVLibraryPicker: View {
    @Environment(TVModel.self) private var model
    @State private var bookIDs: Set<String> = []
    @State private var musicIDs: Set<String> = []

    var body: some View {
        List {
            Section("Audiobook libraries") {
                ForEach(model.sections) { section in row(section, selection: $bookIDs) }
            }
            Section("Music libraries") {
                ForEach(model.sections) { section in row(section, selection: $musicIDs) }
            }
            Section {
                Button("Continue") {
                    let order = model.sections.map(\.key)
                    model.chooseLibraries(
                        books: order.filter(bookIDs.contains),
                        music: order.filter(musicIDs.contains)
                    )
                }
                .disabled(bookIDs.isEmpty && musicIDs.isEmpty)
            } footer: {
                Text("Choose one or more libraries for each. Several libraries are combined into one.")
            }
        }
        .task {
            bookIDs = Set(model.bookSectionIDs)
            musicIDs = Set(model.musicSectionIDs)
        }
    }

    private func row(_ section: PlexDirectory, selection: Binding<Set<String>>) -> some View {
        Button {
            if selection.wrappedValue.contains(section.key) { selection.wrappedValue.remove(section.key) }
            else { selection.wrappedValue.insert(section.key) }
        } label: {
            HStack {
                Text(section.title)
                Spacer()
                Image(systemName: selection.wrappedValue.contains(section.key) ? "checkmark.circle.fill" : "circle")
            }
        }
    }
}

// MARK: - Main

struct TVMainView: View {
    @Environment(TVModel.self) private var model
    @Environment(TVPlayer.self) private var player

    var body: some View {
        @Bindable var player = player
        ZStack {
            TVBackdrop(tint: player.current != nil ? player.tint : TVTheme.defaultTint)
            TabView {
                Tab("Home", systemImage: "house") { TVHomeTab() }
                Tab("Audiobooks", systemImage: "books.vertical") { TVBooksTab() }
                Tab("Music", systemImage: "music.note") { TVMusicTab() }
                Tab("Search", systemImage: "magnifyingglass") { TVSearchTab() }
                Tab("Settings", systemImage: "gearshape") { TVSettingsTab() }
            }
        }
        .overlay(alignment: .bottom) {
            if let current = player.current, !player.showsNowPlaying {
                Button { player.showsNowPlaying = true } label: {
                    HStack(spacing: 18) {
                        Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                        VStack(alignment: .leading, spacing: 2) {
                            MarqueeText(current.title).font(.display(.headline, .semibold))
                            Text(current.subtitle).font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(width: 520, alignment: .leading)
                }
                .buttonStyle(.glass)
                .padding(40)
            }
        }
        .fullScreenCover(isPresented: $player.showsNowPlaying) { TVNowPlayingView() }
        .tvAlert($player.errorMessage, when: !player.showsNowPlaying)
        .tvAlert(Binding(get: { model.errorMessage }, set: { model.errorMessage = $0 }), when: !player.showsNowPlaying)
    }
}

struct TVCover: View {
    let url: URL?
    let title: String

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [.brown.opacity(0.6), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                    Text(title).font(.ui(.headline)).multilineTextAlignment(.center).padding()
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct TVCoverButton: View {
    let item: PlexMetadata
    var music = false
    @Environment(TVModel.self) private var model

    /// Author, or the time left for a started book.
    private var caption: String {
        if !music, let progress = model.progress(for: item) {
            if let ms = item.duration, ms > 0 {
                return "\(TimeFormat.duration(Double(ms) / 1000 * (1 - progress))) left"
            }
            return "\(Int((1 - progress) * 100))% left"
        }
        return item.parentTitle ?? item.originalTitle ?? ""
    }

    var body: some View {
        NavigationLink {
            if music { TVAlbumDetail(album: item) } else { TVBookDetail(book: item) }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                TVCover(url: model.imageURL(item.thumb), title: item.title)
                    .frame(width: 260, height: 260)
                    .overlay(alignment: .topTrailing) {
                        if !music, let progress = model.progress(for: item) { TVRing(progress: progress) }
                    }
                Text(item.title).font(.ui(.callout, .semibold)).lineLimit(1)
                Text(caption).font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: 260)
        }
        .buttonStyle(.borderless)
    }
}

/// Wide "Continue Listening" card.
struct TVHeroCard: View {
    let item: PlexMetadata
    @Environment(TVModel.self) private var model

    var body: some View {
        NavigationLink { TVBookDetail(book: item) } label: {
            ZStack(alignment: .bottomLeading) {
                TVCover(url: model.imageURL(item.thumb, size: 1024), title: item.title)
                    .frame(width: 760, height: 430)
                LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 6) {
                    Text("CONTINUE LISTENING").font(.ui(.caption, .bold)).foregroundStyle(.white.opacity(0.7))
                    Text(item.title).font(.display(.title, .bold)).lineLimit(1)
                    Text(item.parentTitle ?? "").font(.ui(.headline)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
                .padding(30)
            }
            .frame(width: 760, height: 430)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
        .buttonStyle(.borderless)
    }
}

struct TVSectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.display(.title2, .bold)).padding(.horizontal, 60)
    }
}

struct TVShelfGrid: View {
    let title: String
    let items: [PlexMetadata]
    var emptyMessage: String

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 40)], alignment: .leading, spacing: 50) {
                ForEach(items) { TVCoverButton(item: $0, music: true) }
            }
            .padding(60)
        }
        .overlay { if items.isEmpty { ContentUnavailableView(title, systemImage: "books.vertical", description: Text(emptyMessage)) } }
    }
}

// MARK: - Details

/// Book page: cover and actions stay on the left, facts, summary and lists scroll on the right.
struct TVBookDetail: View {
    let book: PlexMetadata
    @Environment(TVModel.self) private var model
    @Environment(TVPlayer.self) private var player
    @State private var tracks: [PlexMetadata] = []
    @State private var fileChapters: [Chapter] = []
    @State private var tab = Tab.chapters
    @State private var summaryExpanded = false
    private let stats = TVStats.shared
    private let bookmarks = TVBookmarks.shared

    enum Tab: String, CaseIterable { case chapters = "Chapters", bookmarks = "Bookmarks", history = "History", details = "Details" }

    var body: some View {
        HStack(alignment: .top, spacing: 70) {
            sidebar.frame(width: 500, alignment: .leading)
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    statTiles
                    if let summary = book.summary?.nonEmpty { about(summary) }
                    Picker("Section", selection: $tab) {
                        ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    LazyVStack(spacing: 4) {
                        switch tab {
                        case .chapters: chapterRows
                        case .bookmarks: bookmarkRows
                        case .history: historyRows
                        case .details: detailRows
                        }
                    }
                }
                .padding(.vertical, 30)
                .padding(.horizontal, 10)
            }
        }
        .padding(.horizontal, 90)
        .padding(.top, 60)
        .background { TVTitleBackdrop(url: model.imageURL(book.thumb, size: 256)) }
        // Runs again when the player closes, so Resume never uses an old position.
        .task(id: player.showsNowPlaying) {
            if !player.showsNowPlaying { await load() }
        }
    }

    private func load() async {
        guard let server = model.server else { return }
        let loaded = ((try? await server.cachedChildren(book.ratingKey)) ?? [])
            .filter { $0.part != nil }
            .sorted { ($0.parentIndex ?? 1, $0.index ?? 0) < ($1.parentIndex ?? 1, $1.index ?? 0) }
        if !loaded.isEmpty { tracks = loaded }
        if fileChapters.isEmpty, tracks.count == 1, let track = tracks.first,
           let item = TVPlayer.item(for: track, server: server, subtitle: book.authorName, thumb: book.thumb),
           item.mimeType == "audio/mp4" {
            fileChapters = await TVPlayer.loadChapters(for: item, server: server)
        }
    }

    // MARK: Positions

    private var isCurrent: Bool { player.currentBookID == book.ratingKey }
    private var total: TimeInterval { tracks.reduce(0) { $0 + $1.seconds } }

    private func start(of index: Int) -> TimeInterval { tracks.prefix(index).reduce(0) { $0 + $1.seconds } }

    /// The part last listened to, if the book was started.
    private var resumeIndex: Int? {
        tracks.indices.filter { (tracks[$0].viewOffset ?? 0) > 0 }
            .max { (tracks[$0].lastViewedAt ?? 0) < (tracks[$1].lastViewedAt ?? 0) }
    }

    /// Saved position on the whole book's timeline.
    private var savedPosition: TimeInterval? {
        if model.isFinished(book) { return nil }
        if let index = resumeIndex { return start(of: index) + TimeInterval(tracks[index].viewOffset ?? 0) / 1000 }
        if let index = tracks.firstIndex(where: { ($0.viewCount ?? 0) == 0 }), index > 0 { return start(of: index) }
        return nil
    }

    private var currentChapterIndex: Int? {
        if isCurrent { return player.currentChapterIndex }
        guard let position = savedPosition else { return nil }
        return fileChapters.lastIndex { $0.start <= position }
    }

    // MARK: Playing

    private func play(at position: TimeInterval) {
        guard let server = model.server, !tracks.isEmpty else { return }
        var starts: [TimeInterval] = []
        var offset: TimeInterval = 0
        for track in tracks {
            starts.append(offset)
            offset += track.seconds
        }
        let items = tracks.enumerated().compactMap { index, track in
            TVPlayer.item(
                for: track, server: server,
                title: tracks.count > 1 ? track.title : book.title,
                subtitle: tracks.count > 1 ? book.title : book.authorName,
                thumb: book.thumb, isBook: true,
                bookID: book.ratingKey, bookStart: starts[index]
            )
        }
        let index = starts.lastIndex { $0 <= position } ?? 0
        player.start(items, at: index, offset: max(0, position - starts[index]), server: server)
    }

    private func resume() {
        if isCurrent {
            if !player.isPlaying { player.play() }
            player.showsNowPlaying = true
        } else {
            play(at: savedPosition ?? 0)
        }
    }

    private var playTitle: String {
        if isCurrent { return player.isPlaying ? "Now Playing" : "Resume" }
        if model.isFinished(book) { return "Listen Again" }
        guard let position = savedPosition else { return "Play" }
        let left = total - position
        return left > 0 ? "Resume \u{2022} \(TimeFormat.duration(left))" : "Resume"
    }

    // MARK: Left side

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            TVCover(url: model.imageURL(book.thumb, size: 1024), title: book.title)
                .frame(width: 460, height: 460)
                .shadow(color: .black.opacity(0.5), radius: 40, y: 24)
                .padding(.bottom, 16)
            Text(book.title)
                .font(.display(size: 44, .bold))
                .lineLimit(2)
            Text(book.authorName)
                .font(.ui(.title3, .medium))
                .foregroundStyle(TVTheme.cream.opacity(0.85))
            Button { resume() } label: {
                Label(playTitle, systemImage: "play.fill")
                    .font(.ui(.title3, .semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(TVTheme.cream)
            .foregroundStyle(TVTheme.ink)
            .padding(.top, 16)
            .disabled(tracks.isEmpty)
            HStack(spacing: 20) {
                Button { model.toggleReadingList(book) } label: {
                    Label("Reading List", systemImage: model.isInReadingList(book) ? "bookmark.fill" : "bookmark")
                }
                Button { Task { await setFinished(!model.isFinished(book)) } } label: {
                    Label(model.isFinished(book) ? "Unplayed" : "Finished",
                          systemImage: model.isFinished(book) ? "arrow.uturn.backward" : "checkmark.circle")
                }
            }
        }
    }

    private func setFinished(_ finished: Bool) async {
        // A player still holding this book would report its old position and undo the change.
        if isCurrent { player.stop() }
        await model.setFinished(book, finished)
        await load()
    }

    // MARK: Right side

    private var statTiles: some View {
        HStack(spacing: 20) {
            if let year = book.year { tile("Published", String(year)) }
            if total > 0 { tile("Length", TimeFormat.duration(total)) }
            if let publisher = book.studio?.nonEmpty { tile("Publisher", publisher) }
            if let added = book.addedAt {
                tile("Added", Date(timeIntervalSince1970: TimeInterval(added)).formatted(date: .abbreviated, time: .omitted))
            }
        }
        // Focusable so scrolling back up brings the tiles into view.
        .focusable()
    }

    private func tile(_ label: String, _ value: String) -> some View {
        VStack(spacing: 6) {
            Text(label).font(.ui(.callout)).foregroundStyle(.secondary)
            Text(value)
                .font(.display(.title3, .bold))
                .lineLimit(2).minimumScaleFactor(0.6).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 140)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func about(_ summary: String) -> some View {
        Button { summaryExpanded.toggle() } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(summary).font(.ui(.callout)).lineLimit(summaryExpanded ? nil : 3).multilineTextAlignment(.leading)
                Text(summaryExpanded ? "less" : "read more").font(.ui(.callout, .semibold)).foregroundStyle(.secondary)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.card)
    }

    @ViewBuilder private var chapterRows: some View {
        if fileChapters.count > 1 {
            let current = currentChapterIndex
            ForEach(Array(fileChapters.enumerated()), id: \.element.id) { offset, chapter in
                row(chapter.title, trailing: TimeFormat.clock(chapter.duration), highlighted: offset == current) {
                    play(at: chapter.start)
                }
            }
        } else if tracks.count > 1 {
            let current = isCurrent ? player.index : resumeIndex
            ForEach(Array(tracks.enumerated()), id: \.element.ratingKey) { offset, track in
                row(track.title, trailing: TimeFormat.clock(track.seconds), highlighted: offset == current) {
                    play(at: start(of: offset))
                }
            }
        } else {
            note("No chapters found in this file.")
        }
    }

    @ViewBuilder private var bookmarkRows: some View {
        let items = bookmarks.list(for: book.ratingKey)
        if items.isEmpty {
            note("No bookmarks yet. Use the bookmark button while the book is playing.")
        } else {
            ForEach(items) { item in
                row(item.title, detail: item.date.formatted(date: .abbreviated, time: .shortened),
                    trailing: TimeFormat.clock(item.position)) {
                    play(at: item.position)
                }
                .contextMenu {
                    Button("Delete Bookmark", role: .destructive) { bookmarks.remove(item.id, bookID: book.ratingKey) }
                }
            }
        }
    }

    @ViewBuilder private var historyRows: some View {
        let items = stats.history(for: book.ratingKey)
        if items.isEmpty {
            note("Your listening sessions for this book on this Apple TV will appear here.")
        } else {
            ForEach(items) { item in
                row(item.end.formatted(date: .abbreviated, time: .shortened),
                    detail: "\(TimeFormat.clock(item.from)) \u{2192} \(TimeFormat.clock(item.to))",
                    trailing: TimeFormat.duration(item.seconds)) {
                    play(at: item.from)
                }
            }
        }
    }

    /// Label and value pairs for the Details tab, built one at a time to keep the compiler happy.
    private var details: [(String, String)] {
        let length: String = total > 0 ? TimeFormat.duration(total) : ""
        let released: String = book.originallyAvailableAt ?? book.year.map { String($0) } ?? ""
        let publisher: String = book.studio ?? ""
        let files: String = tracks.isEmpty ? "" : String(tracks.count)
        let genres: String = book.genres.map { $0.tag }.joined(separator: ", ")
        let collections: String = book.collections.map { $0.tag }.joined(separator: ", ")
        var rows: [(String, String)] = []
        rows.append(("Author", book.authorName))
        rows.append(("Length", length))
        rows.append(("Released", released))
        rows.append(("Publisher", publisher))
        rows.append(("Files", files))
        rows.append(("Genres", genres))
        rows.append(("Collections", collections))
        return rows.filter { !$0.1.isEmpty }
    }

    @ViewBuilder private var detailRows: some View {
        let rows = details
        ForEach(rows, id: \.0) { label, value in
            Button {} label: {
                HStack(alignment: .top) {
                    Text(label).foregroundStyle(.secondary).frame(width: 220, alignment: .leading)
                    Text(value).multilineTextAlignment(.leading)
                    Spacer()
                }
                .padding(.vertical, 8).padding(.horizontal, 20)
            }
            .buttonStyle(.card)
        }
    }

    private func row(_ title: String, detail: String? = nil, trailing: String, highlighted: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 20) {
                if highlighted { Image(systemName: "waveform").foregroundStyle(TVTheme.defaultTint) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    if let detail { Text(detail).font(.ui(.caption)).foregroundStyle(.secondary) }
                }
                Spacer()
                Text(trailing).foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.ui(.callout))
            .padding(.vertical, 8).padding(.horizontal, 20)
            .background(highlighted ? TVTheme.defaultTint.opacity(0.3) : .clear)
        }
        .buttonStyle(.card)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.ui(.callout)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TVAlbumDetail: View {
    let album: PlexMetadata
    @Environment(TVModel.self) private var model
    @Environment(TVPlayer.self) private var player
    @State private var tracks: [PlexMetadata] = []

    private var summary: String {
        var parts: [String] = []
        if let genre = album.genres.first?.tag { parts.append(genre) }
        if let year = album.year { parts.append(String(year)) }
        if !tracks.isEmpty {
            parts.append("\(tracks.count) song\(tracks.count == 1 ? "" : "s")")
            let total = tracks.reduce(0) { $0 + $1.seconds }
            parts.append("\(Int((total / 60).rounded())) min")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 80) {
            // Left: cover and actions stay in place while the songs scroll.
            VStack(alignment: .leading, spacing: 14) {
                TVCover(url: model.imageURL(album.thumb, size: 1024), title: album.title)
                    .frame(width: 560, height: 560)
                    .shadow(color: .black.opacity(0.5), radius: 40, y: 24)
                    .padding(.bottom, 26)
                Text(album.title)
                    .font(.display(size: 50, .bold))
                    .lineLimit(2)
                Text(album.parentTitle ?? "")
                    .font(.ui(.title3, .medium))
                    .foregroundStyle(TVTheme.cream.opacity(0.85))
                if !summary.isEmpty {
                    Text(summary).font(.ui(.callout)).foregroundStyle(.secondary)
                }
                HStack(spacing: 20) {
                    Button { play(tracks, from: 0) } label: {
                        Label("Play", systemImage: "play.fill").font(.ui(.title3, .semibold))
                    }
                    Button { play(tracks.shuffled(), from: 0) } label: {
                        Label("Shuffle", systemImage: "shuffle").font(.ui(.title3, .semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(TVTheme.cream)
                .foregroundStyle(TVTheme.ink)
                .padding(.top, 22)
                .disabled(tracks.isEmpty)
            }
            .frame(width: 560, alignment: .leading)

            // Right: the songs.
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(Array(tracks.enumerated()), id: \.element.ratingKey) { offset, track in
                        Button { play(tracks, from: offset) } label: {
                            HStack(spacing: 24) {
                                Group {
                                    if player.current?.id == track.ratingKey {
                                        Image(systemName: "waveform").symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                                            .foregroundStyle(TVTheme.defaultTint)
                                    } else {
                                        Text("\(track.index ?? offset + 1)").foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 56, alignment: .trailing)
                                Text(track.title).lineLimit(1)
                                Spacer()
                                Text(TimeFormat.clock(track.seconds)).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .font(.ui(.title3))
                            .padding(.vertical, 8)
                        }
                        .buttonStyle(.card)
                    }
                }
                .padding(.vertical, 30)
                .padding(.horizontal, 10)
            }
        }
        .padding(.horizontal, 90)
        .padding(.top, 60)
        .background { TVTitleBackdrop(url: model.imageURL(album.thumb, size: 256)) }
        .task {
            guard let server = model.server else { return }
            tracks = ((try? await server.cachedChildren(album.ratingKey)) ?? [])
                .filter { $0.part != nil }
                .sorted { ($0.parentIndex ?? 1, $0.index ?? 0) < ($1.parentIndex ?? 1, $1.index ?? 0) }
        }
    }

    private func play(_ list: [PlexMetadata], from index: Int) {
        guard let server = model.server else { return }
        let artist = album.parentTitle ?? ""
        let items = list.compactMap {
            TVPlayer.item(for: $0, server: server, subtitle: $0.originalTitle ?? artist, thumb: album.thumb)
        }
        player.start(items, at: index, server: server)
    }
}

// MARK: - Now playing

struct TVNowPlayingView: View {
    @Environment(TVPlayer.self) private var player
    @State private var showQueue = false
    @State private var showLyrics = false
    @State private var markedAt: TimeInterval = -1

    private var isBook: Bool { player.current?.isBook ?? false }

    var body: some View {
        ZStack {
            TVBackdrop(tint: player.tint)
            HStack(spacing: 80) {
                Group {
                    if let artwork = player.artwork {
                        Image(uiImage: artwork).resizable().scaledToFit()
                    } else {
                        RoundedRectangle(cornerRadius: 20).fill(.thinMaterial)
                    }
                }
                .frame(width: 620, height: 620)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

                VStack(alignment: .leading, spacing: 22) {
                    if let index = player.currentChapterIndex {
                        Text("CHAPTER \(index + 1) OF \(player.chapters.count)")
                            .font(.ui(.callout, .bold)).foregroundStyle(.secondary)
                    }
                    Text(player.currentChapter?.title ?? player.current?.title ?? "")
                        .font(.display(size: 56, .bold)).lineLimit(2)
                    Text(player.currentChapter != nil
                         ? [player.current?.title, player.current?.subtitle].compactMap { $0 }.joined(separator: " · ")
                         : (player.current?.subtitle ?? ""))
                        .font(.ui(.title2)).foregroundStyle(.secondary)
                    TVScrubber()
                    HStack(spacing: 30) {
                        Button { player.previous() } label: { Image(systemName: "backward.end.fill") }
                        Button { player.skip(by: -15) } label: { Image(systemName: "gobackward.15") }
                        Button { player.togglePlayPause() } label: {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").frame(width: 50)
                        }
                        Button { player.skip(by: 30) } label: { Image(systemName: "goforward.30") }
                        Button { player.next() } label: { Image(systemName: "forward.end.fill") }
                    }
                    .font(.ui(.title))
                    HStack(spacing: 22) {
                        if !isBook, let item = player.current {
                            Button { player.toggleFavourite() } label: {
                                Image(systemName: player.isFavourite(item) ? "heart.fill" : "heart")
                            }
                            Button { player.toggleShuffle() } label: {
                                Image(systemName: "shuffle").foregroundStyle(player.shuffle ? TVTheme.cream : .secondary)
                            }
                            Button { player.cycleRepeat() } label: {
                                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                                    .foregroundStyle(player.repeatMode == .off ? Color.secondary : TVTheme.cream)
                            }
                        }
                        if isBook, let bookID = player.currentBookID {
                            let marked = TVBookmarks.shared.list(for: bookID).contains { abs($0.position - markedAt) < 0.5 }
                            Button {
                                markedAt = player.bookPosition
                                TVBookmarks.shared.add(bookID: bookID, position: markedAt,
                                                       title: player.currentChapter?.title ?? player.current?.title ?? "Bookmark")
                            } label: {
                                Image(systemName: marked ? "bookmark.fill" : "bookmark")
                            }
                        }
                        Button { player.cycleSpeed() } label: {
                            Text(player.rate == 1 ? "1×" : String(format: "%g×", player.rate))
                        }
                        Menu {
                            Button("Off") { player.setSleep(nil) }
                            Button("15 minutes") { player.setSleep(.minutes(15)) }
                            Button("30 minutes") { player.setSleep(.minutes(30)) }
                            Button("45 minutes") { player.setSleep(.minutes(45)) }
                            Button("60 minutes") { player.setSleep(.minutes(60)) }
                            Button(TVSleepOption.endOfChapter.label) { player.setSleep(.endOfChapter) }
                        } label: {
                            Image(systemName: player.sleepActive ? "moon.zzz.fill" : "moon.zzz")
                        }
                        Button { showQueue = true } label: { Image(systemName: "list.bullet") }
                        if !isBook {
                            Button { showLyrics = true } label: { Image(systemName: "quote.bubble") }
                        }
                    }
                    .font(.ui(.title3))
                }
            }
            .padding(80)
        }
        .onPlayPauseCommand { player.togglePlayPause() }
        .sheet(isPresented: $showQueue) { TVQueueView() }
        .sheet(isPresented: $showLyrics) { TVLyricsView() }
        .tvAlert(Binding(get: { player.errorMessage }, set: { player.errorMessage = $0 }), when: true)
    }
}

/// Its own view, so only this part redraws while audio plays.
struct TVScrubber: View {
    @Environment(TVPlayer.self) private var player

    var body: some View {
        VStack(spacing: 10) {
            ProgressView(value: min(player.position, max(player.duration, 1)), total: max(player.duration, 1))
                .tint(TVTheme.cream)
            HStack {
                Text(TimeFormat.clock(player.position))
                Spacer()
                Text("-" + TimeFormat.clock(max(0, player.duration - player.position)))
            }
            .font(.ui(.callout).monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

extension View {
    /// Shows a problem in an alert, only on the screen that is in front.
    func tvAlert(_ message: Binding<String?>, when front: Bool) -> some View {
        alert("Something went wrong", isPresented: Binding(
            get: { front && message.wrappedValue != nil },
            set: { if !$0 { message.wrappedValue = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}

// MARK: - Settings

struct TVSettingsTab: View {
    @Environment(TVModel.self) private var model
    @Environment(TVPlayer.self) private var player
    @AppStorage("tv.leveling") private var leveling = true
    @AppStorage("tv.crossfade") private var crossfade = 0.0

    var body: some View {
        NavigationStack {
            List {
                Section("Plex") {
                    LabeledContent("Server", value: model.server?.name ?? "—")
                    Button("Change Server") { model.changeServer() }
                    Button("Change Libraries") { model.changeLibraries() }
                    Button("Refresh Library") { Task { await model.refresh() } }
                }
                Section("Home") {
                    NavigationLink("Home Layout") { TVHomeCustomizeView() }
                }
                Section("Appearance") {
                    NavigationLink { TypefaceSettingsView() } label: {
                        LabeledContent("Font", value: TypefaceSetting.shared.choice.name)
                    }
                }
                Section("Music") {
                    Toggle("Volume leveling", isOn: $leveling)
                    Picker("Crossfade", selection: $crossfade) {
                        Text("Off").tag(0.0)
                        ForEach([3.0, 5.0, 8.0, 12.0], id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }
                    NavigationLink("Equalizer") { TVEqualizerView() }
                }
                Section {
                    Button("Sign Out", role: .destructive) {
                        player.stop()
                        model.signOut()
                    }
                } footer: {
                    Text("Epilogue for Apple TV streams from your Plex server. Your progress is shared with the iPhone app through Plex.")
                }
            }
            .navigationTitle("Settings")
        }
    }
}

// MARK: - Equalizer

struct TVEqualizerView: View {
    @State private var eq = EQSettings.shared

    private func label(_ f: Float) -> String { f >= 1000 ? "\(Int(f / 1000)) kHz" : "\(Int(f)) Hz" }

    var body: some View {
        List {
            Section {
                Toggle("Equalizer", isOn: Binding(get: { eq.enabled }, set: { eq.setEnabled($0) }))
                Menu("Presets") {
                    ForEach(EQSettings.presets, id: \.name) { preset in
                        Button(preset.name) { eq.apply(preset.gains) }
                    }
                }
            } footer: {
                Text("The equalizer applies to songs that start after you change it.")
            }
            Section("Bands") {
                ForEach(0..<10, id: \.self) { band in
                    HStack(spacing: 24) {
                        Text(label(EQParams.frequencies[band]))
                        Spacer()
                        Button { eq.setGain(band, max(-12, eq.gains[band] - 0.5)) } label: { Image(systemName: "minus") }
                        Text(String(format: "%+.1f dB", eq.gains[band])).monospacedDigit().frame(width: 150)
                        Button { eq.setGain(band, min(12, eq.gains[band] + 0.5)) } label: { Image(systemName: "plus") }
                    }
                }
            }
        }
        .navigationTitle("Equalizer")
    }
}
