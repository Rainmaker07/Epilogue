import SwiftUI

// MARK: - Small pieces

/// Progress bead in the corner of a cover: tan glass with a bright rim.
struct TVRing: View {
    let progress: Double
    private let tan = Color(red: 0.76, green: 0.58, blue: 0.43)

    var body: some View {
        ZStack {
            Circle().fill(tan.opacity(0.55))
            Circle().stroke(.white.opacity(0.12), lineWidth: 5).padding(7)
            Circle().trim(from: 0, to: max(0.05, min(progress, 1)))
                .stroke(.white.opacity(0.95), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(7)
                .shadow(color: .white.opacity(0.5), radius: 3)
        }
        .frame(width: 52, height: 52)
        .glassEffect(.regular.tint(tan.opacity(0.7)), in: Circle())
        .padding(12)
    }
}

extension PlexMetadata {
    /// Plex reports an audiobook's author as the album's parent.
    var authorName: String { parentTitle ?? originalTitle ?? "" }
}

struct TVGroupCard: View {
    let group: TVGroup
    @Environment(TVModel.self) private var model

    var body: some View {
        NavigationLink { TVGroupDetail(group: group) } label: {
            VStack(alignment: .leading, spacing: 10) {
                TVCover(url: model.imageURL(group.books.first?.thumb), title: group.name)
                    .frame(width: 260, height: 260)
                Text(group.name).font(.ui(.callout, .semibold)).lineLimit(1)
                Text("\(group.books.count) book\(group.books.count == 1 ? "" : "s")").font(.ui(.caption)).foregroundStyle(.secondary)
            }
            .frame(width: 260)
        }
        .buttonStyle(.borderless)
    }
}

struct TVGroupDetail: View {
    let group: TVGroup
    @Environment(TVModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Text(group.name).font(.display(.largeTitle, .bold)).padding(.horizontal, 60)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 40)], alignment: .leading, spacing: 50) {
                    ForEach(group.books) { TVCoverButton(item: $0) }
                }
                .padding(.horizontal, 60)
            }
            .padding(.vertical, 40)
        }
        .background { TVTitleBackdrop(url: model.imageURL(group.books.first?.thumb, size: 256)) }
    }
}

// MARK: - Home

struct TVStatsTiles: View {
    @Environment(TVModel.self) private var model
    private let stats = TVStats.shared

    var body: some View {
        HStack(spacing: 30) {
            tile("clock", TimeFormat.duration(stats.thisWeek), "Listened this week")
            tile("flame", "\(stats.streak) day\(stats.streak == 1 ? "" : "s")", "Listening streak")
            tile("checkmark.circle", "\(model.finishedBooks.count)", "Books finished")
        }
        .padding(.horizontal, 14)
    }

    private func tile(_ icon: String, _ value: String, _ caption: String) -> some View {
        HStack(spacing: 22) {
            Image(systemName: icon).font(.ui(.largeTitle)).foregroundStyle(TVTheme.cream.opacity(0.85))
            VStack(alignment: .leading, spacing: 2) {
                Text(value).font(.display(.title2, .bold))
                Text(caption).font(.ui(.callout)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(26)
        .frame(maxWidth: .infinity)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

struct TVHomeTab: View {
    @Environment(TVModel.self) private var model
    private let layout = TVHomeLayout.shared

    private func shelf(_ title: String, _ items: [PlexMetadata], music: Bool = false) -> some View {
        Group {
            if !items.isEmpty {
                TVSectionTitle(title)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 40) { ForEach(items) { TVCoverButton(item: $0, music: music) } }
                        .padding(.horizontal, 60).padding(.vertical, 20)
                }
            }
        }
    }

    @ViewBuilder private func section(_ section: TVHomeSection) -> some View {
        switch section {
        case .stats:
            NavigationLink { TVStatsView() } label: { TVStatsTiles().padding(.vertical, 14) }
                .buttonStyle(.card)
                .padding(.horizontal, 60)
        case .continueListening:
            if !model.continueListening.isEmpty {
                TVSectionTitle("Continue Listening")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 44) { ForEach(model.continueListening.prefix(6)) { TVHeroCard(item: $0) } }
                        .padding(.horizontal, 60).padding(.vertical, 30)
                }
            }
        case .readingList:
            shelf("Reading List", model.readingListBooks)
        case .recentBooks:
            shelf("Recently Added Audiobooks", Array(model.books.sorted { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) }.prefix(15)))
        case .recentMusic:
            shelf("Recently Added Music", Array(model.musicAlbums.sorted { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) }.prefix(15)), music: true)
        case .finished:
            shelf("Finished", Array(model.finishedBooks.prefix(20)))
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 44) {
                    ForEach(layout.entries.filter(\.enabled)) { section($0.section) }
                }
                .padding(.vertical, 40)
            }
            .overlay {
                if model.books.isEmpty && model.musicAlbums.isEmpty {
                    if model.isLoading { ProgressView().controlSize(.large) }
                    else { ContentUnavailableView("Nothing here yet", systemImage: "house", description: Text("Choose your libraries in Settings.")) }
                }
            }
        }
    }
}

struct TVHomeCustomizeView: View {
    private let layout = TVHomeLayout.shared

    var body: some View {
        List {
            Section {
                ForEach(layout.entries) { entry in
                    HStack(spacing: 24) {
                        Button { layout.toggle(entry.section) } label: {
                            Label(entry.section.title, systemImage: entry.enabled ? "checkmark.circle.fill" : "circle")
                        }
                        Spacer()
                        Button { layout.move(entry.section, by: -1) } label: { Image(systemName: "arrow.up") }
                        Button { layout.move(entry.section, by: 1) } label: { Image(systemName: "arrow.down") }
                    }
                }
            } footer: {
                Text("Choose which sections appear on Home and move them up or down.")
            }
        }
        .navigationTitle("Home Layout")
    }
}

// MARK: - Audiobooks

enum TVBookSort: String, CaseIterable, Identifiable {
    case title = "Title", author = "Author", added = "Recently Added", played = "Recently Played", released = "Release Year", length = "Length"
    var id: String { rawValue }
}

enum TVBookFilter: String, CaseIterable, Identifiable {
    case all = "All", unfinished = "Unfinished", readingList = "Reading List", finished = "Finished"
    var id: String { rawValue }
}

struct TVBooksTab: View {
    enum Mode: String, CaseIterable, Identifiable {
        case library = "Library", series = "Series", authors = "Authors", playlists = "Playlists"
        var id: String { rawValue }
    }

    @Environment(TVModel.self) private var model
    @State private var mode = Mode.library
    @State private var filter = TVBookFilter.all
    @State private var sort = TVBookSort.title
    @State private var reversed = false
    @State private var query = ""

    private var filtered: [PlexMetadata] {
        var list = model.books
        let text = query.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty {
            list = list.filter { book in
                book.title.localizedStandardContains(text) || book.authorName.localizedStandardContains(text)
                    || book.collections.contains { $0.tag.localizedStandardContains(text) }
            }
        }
        switch filter {
        case .all: break
        case .unfinished: list = list.filter { !model.isFinished($0) }
        case .readingList: list = list.filter { model.isInReadingList($0) }
        case .finished: list = list.filter { model.isFinished($0) }
        }
        func key(_ b: PlexMetadata) -> String { (b.titleSort ?? b.title) }
        switch sort {
        case .title: list.sort { key($0).localizedStandardCompare(key($1)) == .orderedAscending }
        case .author: list.sort { $0.authorName.localizedStandardCompare($1.authorName) == .orderedAscending }
        case .added: list.sort { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) }
        case .played: list.sort { ($0.lastViewedAt ?? 0) > ($1.lastViewedAt ?? 0) }
        case .released: list.sort { ($0.year ?? 0) > ($1.year ?? 0) }
        case .length: list.sort { ($0.duration ?? 0) > ($1.duration ?? 0) }
        }
        return reversed ? list.reversed() : list
    }

    private func grouped(_ list: [PlexMetadata]) -> [(letter: String, books: [PlexMetadata])]? {
        guard sort == .title || sort == .author else { return nil }
        var map: [String: [PlexMetadata]] = [:]
        var order: [String] = []
        for book in list {
            let source = sort == .author ? book.authorName : (book.titleSort ?? book.title)
            let first = source.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "#"
            let letter = first.rangeOfCharacter(from: .letters) != nil ? first : "#"
            if map[letter] == nil { order.append(letter) }
            map[letter, default: []].append(book)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 30) {
                        Picker("View", selection: $mode) {
                            ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 60)

                        switch mode {
                        case .library: library(proxy)
                        case .series: groups(model.series, "No series", "Series come from Plex collections.")
                        case .authors: groups(model.authors, "No authors", "")
                        case .playlists: groups(model.bookPlaylists, "No playlists", "Plex playlists made of audiobooks show up here.")
                        }
                    }
                    .padding(.vertical, 40)
                }
            }
            .overlay {
                if model.books.isEmpty {
                    if model.isLoading { ProgressView().controlSize(.large) }
                    else {
                        ContentUnavailableView("No audiobooks", systemImage: "books.vertical",
                                               description: Text(model.bookSectionID == nil ? "Choose an audiobook library in Settings." : "Nothing found in this library."))
                    }
                }
            }
            // Again once the books arrive: playlists are sorted against them.
            .task(id: model.books.count) { await model.loadPlaylists() }
        }
    }

    @ViewBuilder private func library(_ proxy: ScrollViewProxy) -> some View {
        let list = filtered              // sorted once per render, not once per use
        let letterGroups = grouped(list)
        HStack(spacing: 20) {
            Picker("Filter", selection: $filter) {
                ForEach(TVBookFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Menu {
                ForEach(TVBookSort.allCases) { option in
                    Button {
                        if sort == option { reversed.toggle() } else { sort = option; reversed = false }
                    } label: {
                        Label(option.rawValue, systemImage: sort == option ? (reversed ? "chevron.down" : "chevron.up") : "")
                    }
                }
            } label: { Label("Sort: \(sort.rawValue)", systemImage: "arrow.up.arrow.down") }
            if let groups = letterGroups, groups.count > 1 {
                Menu {
                    ForEach(groups, id: \.letter) { group in
                        Button(group.letter) { withAnimation { proxy.scrollTo(group.letter, anchor: .top) } }
                    }
                } label: { Label("Jump", systemImage: "textformat.abc") }
            }
        }
        .padding(.horizontal, 60)

        TextField("Search title, author, series", text: $query)
            .frame(maxWidth: 700)
            .padding(.horizontal, 60)

        if list.isEmpty && !model.books.isEmpty {
            Text("No books match.").foregroundStyle(.secondary).padding(.horizontal, 60)
        }
        if let groups = letterGroups {
            ForEach(groups, id: \.letter) { group in
                Text(group.letter).font(.display(.title, .bold)).padding(.horizontal, 60).id(group.letter)
                grid(group.books)
            }
        } else {
            grid(list)
        }
    }

    private func grid(_ books: [PlexMetadata]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 40)], alignment: .leading, spacing: 50) {
            ForEach(books) { TVCoverButton(item: $0) }
        }
        .padding(.horizontal, 60)
    }

    @ViewBuilder private func groups(_ list: [TVGroup], _ emptyTitle: String, _ emptyText: String) -> some View {
        if list.isEmpty {
            ContentUnavailableView(emptyTitle, systemImage: "rectangle.stack", description: Text(emptyText))
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 40)], alignment: .leading, spacing: 50) {
                ForEach(list) { TVGroupCard(group: $0) }
            }
            .padding(.horizontal, 60)
        }
    }
}

// MARK: - Music

struct TVMusicTab: View {
    enum Mode: String, CaseIterable, Identifiable {
        case albums = "Albums", artists = "Artists", songs = "Songs", playlists = "Playlists"
        var id: String { rawValue }
    }

    @Environment(TVModel.self) private var model
    @State private var mode = Mode.albums

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    Picker("View", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 60)

                    switch mode {
                    case .albums:
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 40)], alignment: .leading, spacing: 50) {
                            ForEach(model.musicAlbums) { TVCoverButton(item: $0, music: true) }
                        }
                        .padding(.horizontal, 60)
                    case .artists:
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 40)], alignment: .leading, spacing: 50) {
                            ForEach(model.musicArtists) { TVArtistCard(artist: $0) }
                        }
                        .padding(.horizontal, 60)
                    case .songs:
                        TVSongList(songs: model.songs)
                            .task { await model.loadSongs() }
                    case .playlists:
                        VStack(spacing: 6) {
                            ForEach(model.musicPlaylists) { list in
                                NavigationLink { TVPlaylistDetail(playlist: list) } label: {
                                    HStack {
                                        Image(systemName: "music.note.list")
                                        Text(list.title).lineLimit(1)
                                        Spacer()
                                        Text("\(list.leafCount ?? 0) songs").foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 60)
                        .task(id: model.musicAlbums.count) { await model.loadPlaylists() }
                    }
                }
                .padding(.vertical, 40)
            }
            .overlay {
                if model.musicAlbums.isEmpty {
                    if model.isLoading { ProgressView().controlSize(.large) }
                    else {
                        ContentUnavailableView("No music", systemImage: "music.note",
                                               description: Text(model.musicSectionID == nil ? "Choose a music library in Settings." : "Nothing found in this library."))
                    }
                }
            }
        }
    }
}

struct TVArtistCard: View {
    let artist: PlexMetadata
    @Environment(TVModel.self) private var model

    var body: some View {
        NavigationLink { TVArtistDetail(artist: artist) } label: {
            VStack(spacing: 10) {
                TVCover(url: model.imageURL(artist.thumb), title: artist.title)
                    .frame(width: 260, height: 260)
                    .clipShape(Circle())
                Text(artist.title).font(.ui(.callout, .semibold)).lineLimit(1)
            }
            .frame(width: 260)
        }
        .buttonStyle(.borderless)
    }
}

struct TVArtistDetail: View {
    let artist: PlexMetadata
    @Environment(TVModel.self) private var model
    @State private var albums: [PlexMetadata] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Text(artist.title).font(.display(.largeTitle, .bold)).padding(.horizontal, 60)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 40)], alignment: .leading, spacing: 50) {
                    ForEach(albums) { TVCoverButton(item: $0, music: true) }
                }
                .padding(.horizontal, 60)
            }
            .padding(.vertical, 40)
        }
        .background { TVTitleBackdrop(url: model.imageURL(artist.thumb, size: 256)) }
        .task { albums = (try? await model.server?.cachedChildren(artist.ratingKey)) ?? [] }
    }
}

/// Rows of songs; selecting one plays it and the songs after it.
struct TVSongList: View {
    let songs: [PlexMetadata]
    @Environment(TVModel.self) private var model
    @Environment(TVPlayer.self) private var player

    var body: some View {
        LazyVStack(spacing: 6) {
            ForEach(Array(songs.enumerated()), id: \.element.ratingKey) { offset, song in
                Button { play(from: offset) } label: {
                    HStack(spacing: 20) {
                        TVCover(url: model.imageURL(song.parentThumb ?? song.thumb, size: 256), title: "")
                            .frame(width: 64, height: 64)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(song.title).lineLimit(1)
                            Text(song.originalTitle?.nonEmpty ?? song.grandparentTitle ?? "").font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(TimeFormat.clock(song.seconds)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 60)
    }

    private func play(from offset: Int) {
        guard let server = model.server else { return }
        let window = Array(songs[offset..<min(songs.count, offset + 200)])
        let items = window.compactMap { TVPlayer.songItem($0, server: server) }
        guard !items.isEmpty else { return }
        player.start(items, at: 0, server: server)
    }
}

struct TVPlaylistDetail: View {
    let playlist: PlexMetadata
    @Environment(TVModel.self) private var model
    @Environment(TVPlayer.self) private var player
    @State private var songs: [PlexMetadata] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Text(playlist.title).font(.display(.largeTitle, .bold)).padding(.horizontal, 60)
                HStack(spacing: 24) {
                    Button { play(songs) } label: { Label("Play", systemImage: "play.fill") }
                    Button { play(songs.shuffled()) } label: { Label("Shuffle", systemImage: "shuffle") }
                }
                .disabled(songs.isEmpty)
                .padding(.horizontal, 60)
                TVSongList(songs: songs)
            }
            .padding(.vertical, 40)
        }
        .background { TVTitleBackdrop(url: model.imageURL(playlist.composite ?? playlist.thumb, size: 256)) }
        .task { songs = (try? await model.server?.cachedPlaylistItems(playlist.ratingKey)) ?? [] }
    }

    private func play(_ list: [PlexMetadata]) {
        guard let server = model.server else { return }
        let items = list.prefix(300).compactMap { TVPlayer.songItem($0, server: server) }
        guard !items.isEmpty else { return }
        player.start(items, at: 0, server: server)
    }
}

// MARK: - Search

struct TVSearchTab: View {
    @Environment(TVModel.self) private var model
    @Environment(TVPlayer.self) private var player
    @State private var query = ""
    @State private var results = TVModel.SearchResults()
    @State private var searching = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    if !results.books.isEmpty { shelf("Audiobooks", results.books) }
                    if !results.albums.isEmpty { shelf("Albums", results.albums, music: true) }
                    if !results.artists.isEmpty {
                        TVSectionTitle("Artists")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 40) { ForEach(results.artists) { TVArtistCard(artist: $0) } }
                                .padding(.horizontal, 60).padding(.vertical, 20)
                        }
                    }
                    if !results.songs.isEmpty {
                        TVSectionTitle("Songs")
                        TVSongList(songs: results.songs)
                    }
                }
                .padding(.vertical, 40)
            }
            .overlay {
                if query.count < 2 {
                    ContentUnavailableView("Search", systemImage: "magnifyingglass", description: Text("Find audiobooks, albums, artists and songs."))
                } else if results.isEmpty && !searching {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(text: $query, prompt: "Audiobooks, albums, artists, songs")
            .task(id: query) {
                searching = true
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                results = await model.search(query)
                searching = false
            }
        }
    }

    private func shelf(_ title: String, _ items: [PlexMetadata], music: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TVSectionTitle(title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 40) { ForEach(items) { TVCoverButton(item: $0, music: music) } }
                    .padding(.horizontal, 60).padding(.vertical, 20)
            }
        }
    }
}

// MARK: - Queue and lyrics

struct TVQueueView: View {
    @Environment(TVPlayer.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let current = player.current {
                    Section("Now Playing") {
                        VStack(alignment: .leading) {
                            Text(current.title).font(.ui(.headline))
                            Text(current.subtitle).font(.ui(.caption)).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Up Next") {
                    ForEach(Array(player.items.enumerated()).filter { $0.offset > player.index }, id: \.element.id) { entry in
                        Button { player.jump(to: entry.offset); dismiss() } label: {
                            VStack(alignment: .leading) {
                                Text(entry.element.title).lineLimit(1)
                                Text(entry.element.subtitle).font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .contextMenu {
                            Button("Play Next") { player.playNext(entry.element.id) }
                            Button("Remove from Queue", role: .destructive) { player.removeFromQueue(entry.element.id) }
                        }
                    }
                }
            }
            .navigationTitle("Queue")
        }
    }
}

struct TVLyricsView: View {
    @Environment(TVPlayer.self) private var player

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let lyrics = player.lyrics {
                        let active: Int? = lyrics.isSynced ? lyrics.lines.lastIndex(where: { ($0.time ?? .infinity) <= player.position + 0.2 }) : nil
                        ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { offset, line in
                            Text(line.text.isEmpty ? " " : line.text)
                                .font(.display(.title2, offset == active ? .bold : .regular))
                                .foregroundStyle(!lyrics.isSynced || offset == active ? Color.primary : Color.secondary)
                                .id(offset)
                        }
                        .onChange(of: active) { _, value in
                            if let value { withAnimation { proxy.scrollTo(value, anchor: .center) } }
                        }
                    } else {
                        ContentUnavailableView("No lyrics", systemImage: "quote.bubble",
                                               description: Text("Lyrics show up when the song's file has them embedded."))
                    }
                }
                .padding(60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(TVBackdrop(tint: player.tint))
    }
}
