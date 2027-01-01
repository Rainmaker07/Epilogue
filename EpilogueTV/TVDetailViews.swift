import SwiftUI

// Book, album, artist, series, author and playlist pages.

/// The files of a book or the songs of an album, in order.
private func inOrder(_ list: [PlexMetadata]) -> [PlexMetadata] {
    list.filter { $0.part != nil }
        .sorted { ($0.parentIndex ?? 1, $0.index ?? 0) < ($1.parentIndex ?? 1, $1.index ?? 0) }
}

// MARK: - Book

/// Cover and actions stay on the left; facts, summary and lists scroll on the right.
struct TVBookDetail: View {
    let book: PlexMetadata
    @Environment(TVModel.self) private var model
    @Environment(TVPlayer.self) private var player
    @State private var tracks: [PlexMetadata] = []
    @State private var fileChapters: [Chapter] = []
    @State private var tab = Tab.chapters
    @State private var showingSummary = false
    /// Read from the file, as on the iPhone.
    @State private var narrators: [String] = []
    private let stats = TVStats.shared
    private let bookmarks = TVBookmarks.shared

    enum Tab: String, CaseIterable { case chapters = "Chapters", bookmarks = "Bookmarks", history = "History", details = "Details" }

    var body: some View {
        HStack(alignment: .top, spacing: 80) {
            sidebar
                .frame(width: 500)
                .focusSection()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    heading
                    HStack(spacing: 18) {
                        ForEach(Tab.allCases, id: \.self) { option in
                            Button(option.rawValue) { tab = option }
                                .buttonStyle(TVPillStyle(selected: tab == option))
                        }
                    }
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
                .padding(.horizontal, 20)
            }
            .focusSection()
        }
        .padding(.horizontal, 90)
        .padding(.top, 60)
        .background { TVTitleBackdrop(url: model.imageURL(book.thumb, size: 256)) }
        // Runs again when the player closes, so Resume never uses an old position.
        .task(id: player.showsNowPlaying) {
            if !player.showsNowPlaying { await load() }
        }
        .fullScreenCover(isPresented: $showingSummary) { summarySheet }
    }

    private func load() async {
        guard let server = model.server else { return }
        let loaded = inOrder((try? await server.cachedChildren(book.ratingKey)) ?? [])
        if !loaded.isEmpty { tracks = loaded }
        if fileChapters.isEmpty, tracks.count == 1, let track = tracks.first,
           let item = TVPlayer.item(for: track, server: server, subtitle: book.authorName, thumb: book.thumb),
           item.mimeType == "audio/mp4" {
            fileChapters = await TVPlayer.loadChapters(for: item, server: server)
        }
        await loadNarrators(server)
    }

    private func loadNarrators(_ server: PlexServer) async {
        let key = "\(server.machineIdentifier):\(book.ratingKey)"
        var known = UserDefaults.standard.dictionary(forKey: "tv.narrators") as? [String: [String]] ?? [:]
        if let saved = known[key] { narrators = saved; return }
        guard let track = tracks.first,
              let item = TVPlayer.item(for: track, server: server, subtitle: "", thumb: nil),
              let names = await NarratorTag.read(url: item.url, mimeType: item.mimeType) else { return }
        narrators = names
        // Read again, as another book may have been saved in the meantime. tvOS keeps preferences small.
        known = UserDefaults.standard.dictionary(forKey: "tv.narrators") as? [String: [String]] ?? [:]
        if known.count >= 500 { known = [:] }
        known[key] = names
        UserDefaults.standard.set(known, forKey: "tv.narrators")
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
        let items = TVPlayer.bookItems(book, tracks: tracks, server: server)
        guard !items.isEmpty else { return }
        let index = items.lastIndex { $0.bookStart <= position } ?? 0
        player.start(items, at: index, offset: max(0, position - items[index].bookStart), server: server)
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
        return left > 0 ? "Resume \u{00B7} \(TimeFormat.duration(left)) left" : "Resume"
    }

    // MARK: Left side

    private var sidebar: some View {
        VStack(spacing: 30) {
            TVLargeCover(url: model.imageURL(book.thumb, size: 1024), title: book.title, side: 500)
            Button { resume() } label: { Label(playTitle, systemImage: "play.fill") }
                .buttonStyle(TVPillStyle(selected: true, wide: true))
                .disabled(tracks.isEmpty)
            HStack(spacing: 30) {
                Button { model.toggleReadingList(book) } label: {
                    Image(systemName: model.isInReadingList(book) ? "bookmark.fill" : "bookmark")
                }
                .buttonStyle(TVRoundStyle(on: model.isInReadingList(book)))
                .accessibilityLabel("Reading List")
                Button { Task { await setFinished(!model.isFinished(book)) } } label: {
                    Image(systemName: model.isFinished(book) ? "checkmark.circle.fill" : "checkmark")
                }
                .buttonStyle(TVRoundStyle(on: model.isFinished(book)))
                .accessibilityLabel(model.isFinished(book) ? "Mark as Unplayed" : "Mark as Finished")
                if book.summary?.nonEmpty != nil {
                    Button { showingSummary = true } label: { Image(systemName: "info") }
                        .buttonStyle(TVRoundStyle())
                        .accessibilityLabel("Summary")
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

    /// "24h 38m · 1851 · 135 chapters · Dune, book 1"
    private var facts: String {
        let count = fileChapters.count > 1 ? fileChapters.count : tracks.count
        var parts: [String] = []
        if total > 0 { parts.append(TimeFormat.duration(total)) }
        if let year = book.year { parts.append(String(year)) }
        if count > 1 { parts.append("\(count) chapters") }
        if let series = model.series.first(where: { $0.books.contains { $0.ratingKey == book.ratingKey } }),
           let index = series.books.firstIndex(where: { $0.ratingKey == book.ratingKey }) {
            parts.append("\(series.name), book \(index + 1)")
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(book.title)
                .font(.display(size: 60, .bold))
                .lineLimit(3)
            Text(narrators.isEmpty ? book.authorName : "\(book.authorName) · read by \(narrators.joined(separator: ", "))")
                .lineLimit(2)
                .font(.ui(.title3, .medium))
                .foregroundStyle(TVTheme.cream.opacity(0.85))
            if !facts.isEmpty {
                Text(facts).font(.ui(.callout)).foregroundStyle(.white.opacity(0.65))
            }
            if let summary = book.summary?.nonEmpty {
                Text(summary).font(.ui(.callout)).lineLimit(3).padding(.top, 8)
            }
        }
    }

    private var summarySheet: some View {
        ZStack {
            TVTitleBackdrop(url: model.imageURL(book.thumb, size: 256))
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(book.title).font(.display(.title2, .bold))
                    // One focusable block per paragraph, so a long summary scrolls.
                    ForEach(Array((book.summary ?? "").components(separatedBy: "\n").enumerated()), id: \.offset) { _, text in
                        if !text.isEmpty { Text(text).font(.ui(.title3)).focusable() }
                    }
                }
                .frame(maxWidth: 1200, alignment: .leading)
                .padding(80)
            }
        }
    }

    @ViewBuilder private var chapterRows: some View {
        if fileChapters.count > 1 {
            let current = currentChapterIndex
            ForEach(Array(fileChapters.enumerated()), id: \.element.id) { offset, chapter in
                row(number: "\(offset + 1)", current: offset == current, done: current.map { offset < $0 } ?? model.isFinished(book),
                    title: chapter.title, trailing: TimeFormat.clock(chapter.duration)) {
                    play(at: chapter.start)
                }
            }
        } else if tracks.count > 1 {
            let current = isCurrent ? player.index : resumeIndex
            ForEach(Array(tracks.enumerated()), id: \.element.ratingKey) { offset, track in
                row(number: "\(offset + 1)", current: offset == current, done: current.map { offset < $0 } ?? model.isFinished(book),
                    title: track.title, trailing: TimeFormat.clock(track.seconds)) {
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
                row(title: item.title, detail: item.date.formatted(date: .abbreviated, time: .shortened),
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
                row(title: item.end.formatted(date: .abbreviated, time: .shortened),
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
        rows.append(("Narrator", narrators.joined(separator: ", ")))
        rows.append(("Length", length))
        rows.append(("Released", released))
        rows.append(("Publisher", publisher))
        rows.append(("Files", files))
        let added: String = book.addedAt.map {
            Date(timeIntervalSince1970: TimeInterval($0)).formatted(date: .abbreviated, time: .omitted)
        } ?? ""
        rows.append(("Added", added))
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
            }
            .buttonStyle(TVRowStyle())
        }
    }

    private func row(number: String? = nil, current: Bool = false, done: Bool = false, title: String, detail: String? = nil,
                     trailing: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            TVLine(number: number, playing: current, done: done, title: title, detail: detail, trailing: trailing)
        }
        .buttonStyle(TVRowStyle(current: current))
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.ui(.callout)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Album

/// Header on top, songs in two columns, more by the artist below.
struct TVAlbumDetail: View {
    let album: PlexMetadata
    @Environment(TVModel.self) private var model
    @Environment(TVPlayer.self) private var player
    @State private var tracks: [PlexMetadata] = []
    /// Set once the heart was pressed here.
    @State private var liked: Bool?

    private var isLiked: Bool { liked ?? ((album.userRating ?? 0) >= 9) }

    private var summary: String {
        var parts: [String] = []
        if let artist = album.parentTitle { parts.append(artist) }
        if let year = album.year { parts.append(String(year)) }
        if !tracks.isEmpty {
            parts.append("\(tracks.count) song\(tracks.count == 1 ? "" : "s")")
            let total = tracks.reduce(0) { $0 + $1.seconds }
            parts.append("\(Int((total / 60).rounded())) min")
        }
        return parts.joined(separator: " · ")
    }

    private var others: [PlexMetadata] {
        guard let artist = album.parentRatingKey else { return [] }
        return model.musicAlbums.filter { $0.parentRatingKey == artist && $0.ratingKey != album.ratingKey }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                header
                    .padding(.horizontal, 90)
                    .focusSection()
                songs
                    .padding(.horizontal, 90)
                    .focusSection()
                if !others.isEmpty {
                    TVSectionTitle("More by \(album.parentTitle ?? "this artist")")
                        .padding(.horizontal, 30)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 40) { ForEach(others) { TVCoverButton(item: $0, music: true) } }
                            .padding(.horizontal, 90).padding(.vertical, 20)
                    }
                    .focusSection()
                }
            }
            .padding(.vertical, 60)
        }
        .background { TVTitleBackdrop(url: model.imageURL(album.thumb, size: 256)) }
        .task {
            guard let server = model.server else { return }
            tracks = inOrder((try? await server.cachedChildren(album.ratingKey)) ?? [])
        }
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 60) {
            TVLargeCover(url: model.imageURL(album.thumb, size: 1024), title: album.title, side: 360)
            VStack(alignment: .leading, spacing: 14) {
                TVEyebrow(text: "Album")
                Text(album.title).font(.display(size: 64, .bold)).lineLimit(3)
                Text(summary).font(.ui(.title3)).foregroundStyle(.white.opacity(0.7))
                HStack(spacing: 24) {
                    Button { play(tracks, from: 0, shuffled: false) } label: { Label("Play", systemImage: "play.fill") }
                        .buttonStyle(TVPillStyle(selected: true))
                    Button { play(tracks, from: Int.random(in: tracks.indices), shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle") }
                        .buttonStyle(TVPillStyle())
                    Button { toggleLike() } label: { Image(systemName: isLiked ? "heart.fill" : "heart") }
                        .buttonStyle(TVRoundStyle(size: 76))
                        .accessibilityLabel("Favourite")
                }
                .disabled(tracks.isEmpty)
                .padding(.top, 16)
            }
            Spacer()
        }
    }

    /// Read down the left column, then the right one.
    private var songs: some View {
        let half = (tracks.count + 1) / 2
        return HStack(alignment: .top, spacing: 50) {
            column(0..<half)
            column(half..<tracks.count)
        }
    }

    private func column(_ range: Range<Int>) -> some View {
        LazyVStack(spacing: 4) {
            ForEach(range, id: \.self) { offset in
                if tracks.indices.contains(offset) { row(offset) }
            }
        }
    }

    private func row(_ offset: Int) -> some View {
        let track = tracks[offset]
        let current = player.current?.id == track.ratingKey
        return Button { play(tracks, from: offset) } label: {
            TVLine(number: "\(track.index ?? offset + 1)", playing: current, title: track.title,
                   trailing: TimeFormat.clock(track.seconds))
        }
        .buttonStyle(TVRowStyle(current: current))
    }

    private func toggleLike() {
        guard let server = model.server else { return }
        let like = !isLiked
        liked = like
        Task {
            do { try await server.rate(album.ratingKey, rating: like ? 10 : nil) } catch { liked = !like }
        }
    }

    private func play(_ list: [PlexMetadata], from index: Int, shuffled: Bool? = nil) {
        guard let server = model.server else { return }
        let artist = album.parentTitle ?? ""
        let items = list.compactMap { track -> TVPlayItem? in
            var item = TVPlayer.item(for: track, server: server, subtitle: track.originalTitle ?? artist, thumb: album.thumb)
            item?.album = album.title
            return item
        }
        player.start(items, at: index, server: server, shuffled: shuffled)
    }
}

// MARK: - Artist

struct TVArtistDetail: View {
    let artist: PlexMetadata
    @Environment(TVModel.self) private var model
    @Environment(TVPlayer.self) private var player
    @State private var albums: [PlexMetadata] = []
    @State private var songs: [PlexMetadata] = []

    private var mostPlayed: [PlexMetadata] {
        Array(songs.filter { ($0.viewCount ?? 0) > 0 }.sorted { ($0.viewCount ?? 0) > ($1.viewCount ?? 0) }.prefix(5))
    }

    private var counts: String {
        var parts: [String] = []
        if !albums.isEmpty { parts.append("\(albums.count) album\(albums.count == 1 ? "" : "s")") }
        if !songs.isEmpty { parts.append("\(songs.count) song\(songs.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                header
                    .padding(.horizontal, 90)
                    .focusSection()
                TVSectionTitle("Albums").padding(.horizontal, 30)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 40) { ForEach(albums) { TVCoverButton(item: $0, music: true) } }
                        .padding(.horizontal, 90).padding(.vertical, 20)
                }
                .focusSection()
                if !mostPlayed.isEmpty {
                    TVSectionTitle("Most Played").padding(.horizontal, 30)
                    TVSongList(songs: mostPlayed)
                        .padding(.horizontal, 30)
                        .focusSection()
                }
            }
            .padding(.vertical, 60)
        }
        .background { TVTitleBackdrop(url: model.imageURL(artist.thumb, size: 256)) }
        .task {
            albums = (try? await model.server?.cachedChildren(artist.ratingKey)) ?? []
            songs = (try? await model.server?.cachedAllLeaves(artist.ratingKey)) ?? []
        }
    }

    private var header: some View {
        HStack(spacing: 60) {
            TVCover(url: model.imageURL(artist.thumb, size: 1024), title: artist.title)
                .frame(width: 300, height: 300)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 14) {
                TVEyebrow(text: "Artist")
                Text(artist.title).font(.display(size: 64, .bold)).lineLimit(3)
                Text(counts).font(.ui(.title3)).foregroundStyle(.white.opacity(0.7))
                HStack(spacing: 24) {
                    Button { play(songs, shuffled: false) } label: { Label("Play", systemImage: "play.fill") }
                        .buttonStyle(TVPillStyle(selected: true))
                    Button { play(songs, shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle") }
                        .buttonStyle(TVPillStyle())
                }
                .disabled(songs.isEmpty)
                .padding(.top, 16)
            }
            Spacer()
        }
    }

    private func play(_ list: [PlexMetadata], shuffled: Bool) {
        guard let server = model.server else { return }
        // At most 300 at a time; shuffling picks them from all the songs.
        let chosen = shuffled && list.count > 300 ? list.indices.shuffled().prefix(300).sorted().map { list[$0] } : list
        let items = chosen.prefix(300).compactMap { TVPlayer.songItem($0, server: server) }
        guard !items.isEmpty else { return }
        player.start(items, at: shuffled ? Int.random(in: items.indices) : 0, server: server, shuffled: shuffled)
    }
}

// MARK: - Series and author

/// The books of a series (numbered), an author or a book playlist, with where you are in each.
struct TVGroupDetail: View {
    let group: TVGroup
    @Environment(TVModel.self) private var model
    @Environment(TVPlayer.self) private var player

    private var numbered: Bool { !group.isPlaylist && !group.isAuthor }

    private var eyebrow: String {
        if group.isPlaylist { return "Playlist" }
        if group.isAuthor { return "Author" }
        let authors = Set(group.books.map(\.authorName))
        if authors.count == 1, let author = authors.first, !author.isEmpty { return "Series · \(author)" }
        return "Series"
    }

    private var summary: String {
        var parts = ["\(group.books.count) book\(group.books.count == 1 ? "" : "s")"]
        let hours = group.books.reduce(0) { $0 + ($1.duration ?? 0) } / 3_600_000
        if hours > 0 { parts.append("\(hours) h") }
        let finished = group.books.filter { model.isFinished($0) }.count
        if finished > 0 { parts.append("\(finished) finished") }
        return parts.joined(separator: " · ")
    }

    /// The book to carry on with: one that's started, or the first not finished.
    private var next: (index: Int, book: PlexMetadata)? {
        let unfinished = group.books.enumerated().filter { !model.isFinished($0.element) }
        let started = unfinished.first { model.progress(for: $0.element) != nil }
        return (started ?? unfinished.first).map { (index: $0.offset, book: $0.element) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 50) {
                VStack(alignment: .leading, spacing: 14) {
                    TVEyebrow(text: eyebrow)
                    Text(group.name).font(.display(size: 64, .bold)).lineLimit(3)
                    Text(summary).font(.ui(.title3)).foregroundStyle(.white.opacity(0.7))
                    if let next {
                        let started = model.progress(for: next.book) != nil
                        let name = numbered ? "Book \(next.index + 1)" : next.book.title
                        Button { carryOn(next.book) } label: {
                            Label("\(started ? "Continue" : "Start") \(name)", systemImage: "play.fill")
                        }
                        .buttonStyle(TVPillStyle(selected: true))
                        .padding(.top, 16)
                    }
                }
                .padding(.horizontal, 90)
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 40, alignment: .top)], alignment: .leading, spacing: 50) {
                    ForEach(Array(group.books.enumerated()), id: \.element.ratingKey) { offset, book in
                        cell(book, number: numbered ? offset + 1 : nil)
                    }
                }
                .padding(.horizontal, 90)
                .focusSection()
            }
            .padding(.vertical, 60)
        }
        .background { TVTitleBackdrop(url: model.imageURL(group.books.first?.thumb, size: 256)) }
    }

    private func status(_ book: PlexMetadata) -> String {
        if model.isFinished(book) { return "Finished" }
        if let progress = model.progress(for: book) { return "\(Int(progress * 100))% listened" }
        return "Not started"
    }

    private func cell(_ book: PlexMetadata, number: Int?) -> some View {
        NavigationLink { TVBookDetail(book: book) } label: {
            VStack(alignment: .leading, spacing: 10) {
                TVCover(url: model.imageURL(book.thumb), title: book.title)
                    .frame(width: 260, height: 260)
                    .overlay(alignment: .topLeading) {
                        if let number {
                            Text("\(number)")
                                .font(.ui(.callout, .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 16).padding(.vertical, 6)
                                .background(.black.opacity(0.7), in: Capsule())
                                .padding(10)
                        }
                    }
                    .tvFocusRing()
                LongTitle(text: book.title).font(.ui(.callout, .semibold))
                Text(status(book)).font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(1)
                TVBar(fraction: model.isFinished(book) ? 1 : (model.progress(for: book) ?? 0), height: 6)
            }
            .frame(width: 260)
        }
        .buttonStyle(TVCoverStyle())
    }

    private func carryOn(_ book: PlexMetadata) {
        if player.currentBookID == book.ratingKey {
            if !player.isPlaying { player.play() }
            player.showsNowPlaying = true
            return
        }
        guard let server = model.server else { return }
        Task {
            await player.startBook(book, server: server)
            if player.currentBookID == book.ratingKey { player.showsNowPlaying = true }
        }
    }
}

// MARK: - Playlist

/// A music playlist as a table. Hold a song to move it.
struct TVPlaylistDetail: View {
    let playlist: PlexMetadata
    @Environment(TVModel.self) private var model
    @Environment(TVPlayer.self) private var player
    @State private var songs: [PlexMetadata] = []
    @State private var newTitle: String?
    @State private var renaming = false
    @State private var typed = ""
    @State private var moving = false

    private var title: String { newTitle ?? playlist.title }
    private var editable: Bool { playlist.smart != true }

    private var summary: String {
        let total = songs.reduce(0) { $0 + $1.seconds }
        return "\(songs.count) song\(songs.count == 1 ? "" : "s") · \(TimeFormat.duration(total))"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                header
                    .focusSection()
                LazyVStack(spacing: 4) {
                    columns(number: Text(""), title: Text("Title"), artist: Text("Artist"), album: Text("Album"), time: Text("Time"))
                        .font(.ui(.caption, .bold))
                        .foregroundStyle(.white.opacity(0.6))
                        .padding(.horizontal, 24)
                    ForEach(Array(songs.enumerated()), id: \.offset) { offset, song in
                        row(offset, song)
                    }
                }
                .focusSection()
            }
            .padding(.horizontal, 90)
            .padding(.vertical, 60)
        }
        .background { TVTitleBackdrop(url: model.imageURL(playlist.composite ?? playlist.thumb, size: 256)) }
        .task { await load() }
        .alert("Rename Playlist", isPresented: $renaming) {
            TextField("Name", text: $typed)
            Button("Rename") { rename() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func load() async {
        songs = (try? await model.server?.cachedPlaylistItems(playlist.ratingKey)) ?? []
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 60) {
            TVLargeCover(url: model.imageURL(playlist.composite ?? playlist.thumb, size: 1024), title: title, side: 320)
            VStack(alignment: .leading, spacing: 14) {
                TVEyebrow(text: "Playlist")
                Text(title).font(.display(size: 64, .bold)).lineLimit(3)
                Text(summary).font(.ui(.title3)).foregroundStyle(.white.opacity(0.7))
                HStack(spacing: 24) {
                    Button { play(songs, from: 0, shuffled: false) } label: { Label("Play", systemImage: "play.fill") }
                        .buttonStyle(TVPillStyle(selected: true))
                        .disabled(songs.isEmpty)
                    Button { play(songs, from: Int.random(in: songs.indices), shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle") }
                        .buttonStyle(TVPillStyle())
                        .disabled(songs.isEmpty)
                    Button {
                        typed = title
                        renaming = true
                    } label: { Image(systemName: "pencil") }
                        .buttonStyle(TVRoundStyle(size: 76))
                        .accessibilityLabel("Rename")
                }
                .padding(.top, 16)
                if editable {
                    Text("Hold a song to move it.").font(.ui(.caption)).foregroundStyle(.white.opacity(0.6))
                }
            }
            Spacer()
        }
    }

    private func columns<Number: View, Title: View>(number: Number, title: Title, artist: Text, album: Text, time: Text) -> some View {
        HStack(spacing: 24) {
            number.frame(width: 68)
            title.frame(maxWidth: .infinity, alignment: .leading)
            artist.lineLimit(1).frame(width: 360, alignment: .leading)
            album.lineLimit(1).frame(width: 360, alignment: .leading)
            time.lineLimit(1).frame(width: 110, alignment: .trailing)
        }
    }

    private func row(_ offset: Int, _ song: PlexMetadata) -> some View {
        let current = player.current?.id == song.ratingKey
        return Button { play(songs, from: offset) } label: {
            columns(
                number: TVItemThumb(thumb: song.parentThumb ?? song.thumb, side: 56),
                title: LongTitle(text: song.title),
                artist: Text(song.originalTitle?.nonEmpty ?? song.grandparentTitle ?? "").foregroundStyle(.secondary),
                album: Text(song.parentTitle ?? "").foregroundStyle(.secondary),
                time: Text(TimeFormat.clock(song.seconds)).foregroundStyle(.secondary)
            )
        }
        .buttonStyle(TVRowStyle(current: current))
        .contextMenu {
            if editable {
                if offset > 0 {
                    Button("Move Up") { move(from: offset, to: offset - 1) }
                    Button("Move to Top") { move(from: offset, to: 0) }
                }
                if offset < songs.count - 1 {
                    Button("Move Down") { move(from: offset, to: offset + 1) }
                }
            }
        }
    }

    /// Moves on screen right away; if Plex doesn't take it, the list is read again.
    private func move(from: Int, to: Int) {
        guard !moving, let server = model.server, songs.indices.contains(from), songs.indices.contains(to),
              let itemID = songs[from].playlistItemID else { return }
        moving = true
        let song = songs.remove(at: from)
        songs.insert(song, at: to)
        let after: String? = to > 0 ? songs[to - 1].playlistItemID : nil
        Task {
            do {
                try await server.movePlaylistItem(playlist.ratingKey, itemID: itemID, after: after)
                _ = try? await server.cachedPlaylistItems(playlist.ratingKey)
            } catch {
                model.errorMessage = error.localizedDescription
                await load()
            }
            moving = false
        }
    }

    private func rename() {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != title, let server = model.server else { return }
        Task {
            do {
                try await server.renamePlaylist(playlist.ratingKey, title: name)
                newTitle = name
                await model.loadPlaylists()
            } catch {
                model.errorMessage = error.localizedDescription
            }
        }
    }

    private func play(_ list: [PlexMetadata], from index: Int, shuffled: Bool? = nil) {
        guard let server = model.server, list.indices.contains(index) else { return }
        // At most 300 songs at a time, starting with the chosen one; shuffling picks them from the whole list.
        let first = list.count > 300 ? index : 0
        var window = Array(list.dropFirst(first).prefix(300))
        if shuffled == true, list.count > 300 {
            let others = list.indices.filter { $0 != index }.shuffled().prefix(299)
            window = (others + [index]).sorted().map { list[$0] }
        }
        let playable = window.filter { $0.part != nil }
        let items = playable.compactMap { TVPlayer.songItem($0, server: server) }
        guard !items.isEmpty else { return }
        let start = playable.firstIndex { $0.ratingKey == list[index].ratingKey } ?? 0
        player.start(items, at: min(start, items.count - 1), server: server, shuffled: shuffled)
    }
}
