import SwiftUI

struct TVRootView: View {
    @Environment(TVModel.self) private var model

    var body: some View {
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
}

// MARK: - Setup

struct TVSignInView: View {
    @Environment(TVModel.self) private var model

    var body: some View {
        VStack(spacing: 36) {
            Text("Sign in to Plex").font(.system(size: 64, weight: .bold, design: .serif))
            Text("On your phone or computer, go to")
                .font(.title2).foregroundStyle(.secondary)
            Text("plex.tv/link").font(.system(size: 54, weight: .semibold))
            Text("and enter this code").font(.title2).foregroundStyle(.secondary)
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
    @State private var bookID: String?
    @State private var musicID: String?

    var body: some View {
        List {
            Section("Audiobooks library") {
                Picker("Audiobooks", selection: $bookID) {
                    Text("None").tag(String?.none)
                    ForEach(model.sections) { Text($0.title).tag(String?.some($0.key)) }
                }
            }
            Section("Music library") {
                Picker("Music", selection: $musicID) {
                    Text("None").tag(String?.none)
                    ForEach(model.sections) { Text($0.title).tag(String?.some($0.key)) }
                }
            }
            Section {
                Button("Continue") { model.chooseLibraries(books: bookID, music: musicID) }
                    .disabled(bookID == nil && musicID == nil)
            }
        }
        .task {
            bookID = model.bookSectionID
            musicID = model.musicSectionID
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
                Tab("Settings", systemImage: "gearshape") { TVSettingsTab() }
            }
        }
        .overlay(alignment: .bottom) {
            if let current = player.current, !player.showsNowPlaying {
                Button { player.showsNowPlaying = true } label: {
                    HStack(spacing: 18) {
                        Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(current.title).font(.headline).lineLimit(1)
                            Text(current.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(width: 520, alignment: .leading)
                }
                .buttonStyle(.glass)
                .padding(40)
            }
        }
        .fullScreenCover(isPresented: $player.showsNowPlaying) { TVNowPlayingView() }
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
                    Text(title).font(.headline).multilineTextAlignment(.center).padding()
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

    var body: some View {
        NavigationLink {
            if music { TVAlbumDetail(album: item) } else { TVBookDetail(book: item) }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                TVCover(url: model.imageURL(item.thumb), title: item.title)
                    .frame(width: 260, height: 260)
                Text(item.title).font(.callout.weight(.semibold)).lineLimit(1)
                Text(item.parentTitle ?? item.originalTitle ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
                    Text("CONTINUE LISTENING").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.7))
                    Text(item.title).font(.title.weight(.bold)).lineLimit(1)
                    Text(item.parentTitle ?? "").font(.headline).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
                .padding(30)
            }
            .frame(width: 760, height: 430)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
        .buttonStyle(.borderless)
    }
}

struct TVHomeTab: View {
    @Environment(TVModel.self) private var model

    private var recentBooks: [PlexMetadata] {
        Array(model.books.sorted { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) }.prefix(15))
    }
    private var recentAlbums: [PlexMetadata] {
        Array(model.musicAlbums.sorted { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) }.prefix(15))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 44) {
                    if !model.continueListening.isEmpty {
                        TVSectionTitle("Continue Listening")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 44) {
                                ForEach(model.continueListening.prefix(6)) { TVHeroCard(item: $0) }
                            }
                            .padding(.horizontal, 60).padding(.vertical, 30)
                        }
                    }
                    if !recentBooks.isEmpty {
                        TVSectionTitle("Recently Added Audiobooks")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 40) { ForEach(recentBooks) { TVCoverButton(item: $0) } }
                                .padding(.horizontal, 60).padding(.vertical, 20)
                        }
                    }
                    if !recentAlbums.isEmpty {
                        TVSectionTitle("Recently Added Music")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 40) { ForEach(recentAlbums) { TVCoverButton(item: $0, music: true) } }
                                .padding(.horizontal, 60).padding(.vertical, 20)
                        }
                    }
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

struct TVSectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.title2.weight(.bold)).padding(.horizontal, 60)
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

struct TVBooksTab: View {
    @Environment(TVModel.self) private var model

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    if !model.continueListening.isEmpty {
                        TVSectionTitle("Continue Listening")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 40) {
                                ForEach(model.continueListening.prefix(15)) { TVCoverButton(item: $0) }
                            }
                            .padding(.horizontal, 60)
                        }
                    }
                    TVSectionTitle("All Books")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 40)], alignment: .leading, spacing: 50) {
                        ForEach(model.books) { TVCoverButton(item: $0) }
                    }
                    .padding(.horizontal, 60)
                }
                .padding(.vertical, 40)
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
            .navigationDestination(for: PlexMetadata.self) { TVBookDetail(book: $0) }
        }
    }
}

struct TVMusicTab: View {
    @Environment(TVModel.self) private var model

    var body: some View {
        NavigationStack {
            TVShelfGrid(
                title: "No music", items: model.musicAlbums,
                emptyMessage: model.musicSectionID == nil ? "Choose a music library in Settings." : "Nothing found in this library."
            )
            .navigationDestination(for: PlexMetadata.self) { TVAlbumDetail(album: $0) }
        }
    }
}

// MARK: - Details

struct TVBookDetail: View {
    let book: PlexMetadata
    @Environment(TVModel.self) private var model
    @Environment(TVPlayer.self) private var player
    @State private var tracks: [PlexMetadata] = []
    @State private var fileChapters: [Chapter] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                HStack(alignment: .top, spacing: 60) {
                    TVCover(url: model.imageURL(book.thumb, size: 1024), title: book.title)
                        .frame(width: 520, height: 520)
                    VStack(alignment: .leading, spacing: 20) {
                        Text(book.title).font(.system(size: 54, weight: .bold, design: .serif))
                        Text(book.parentTitle ?? "").font(.title2).foregroundStyle(.secondary)
                        if let summary = book.summary, !summary.isEmpty {
                            Text(summary).font(.body).lineLimit(8)
                        }
                        Button { playFromResumePoint() } label: {
                            Label(resumeIndex != nil ? "Resume" : "Play", systemImage: "play.fill")
                                .font(.title3.weight(.semibold))
                        }
                        .disabled(tracks.isEmpty)
                    }
                }
                if fileChapters.count > 1 {
                    Text("Chapters").font(.title2.weight(.bold))
                    ForEach(fileChapters) { chapter in
                        Button { play(from: 0, offset: chapter.start) } label: {
                            HStack {
                                Text("\(chapter.id + 1)").foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
                                Text(chapter.title).lineLimit(1)
                                Spacer()
                                Text(TimeFormat.clock(min(chapter.end, tracks.first?.seconds ?? chapter.end) - chapter.start))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } else if tracks.count > 1 {
                    Text("Chapters").font(.title2.weight(.bold))
                    ForEach(Array(tracks.enumerated()), id: \.element.ratingKey) { offset, track in
                        Button { play(from: offset, offset: 0) } label: {
                            HStack {
                                Text(track.title).lineLimit(1)
                                Spacer()
                                Text(TimeFormat.duration(track.seconds)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .padding(60)
        }
        .background { TVTitleBackdrop(url: model.imageURL(book.thumb, size: 256)) }
        .task {
            guard let server = model.server else { return }
            tracks = ((try? await server.cachedChildren(book.ratingKey)) ?? [])
                .filter { $0.part != nil }
                .sorted { ($0.parentIndex ?? 1, $0.index ?? 0) < ($1.parentIndex ?? 1, $1.index ?? 0) }
            if tracks.count == 1, let track = tracks.first,
               let item = TVPlayer.item(for: track, server: server, subtitle: book.parentTitle ?? "", thumb: book.thumb),
               item.mimeType == "audio/mp4" {
                fileChapters = await TVPlayer.loadChapters(for: item, server: server)
            }
        }
    }

    /// The part that was last being listened to, if any.
    private var resumeIndex: Int? {
        tracks.firstIndex { ($0.viewOffset ?? 0) > 0 }
    }

    private func playFromResumePoint() {
        let index = resumeIndex ?? tracks.firstIndex { ($0.viewCount ?? 0) == 0 } ?? 0
        play(from: index, offset: TimeInterval(tracks[index].viewOffset ?? 0) / 1000)
    }

    private func play(from index: Int, offset: TimeInterval) {
        guard let server = model.server else { return }
        let items = tracks.compactMap {
            TVPlayer.item(
                for: $0, server: server,
                title: tracks.count > 1 ? $0.title : book.title,
                subtitle: tracks.count > 1 ? book.title : (book.parentTitle ?? ""),
                thumb: book.thumb
            )
        }
        player.start(items, at: index, offset: offset, server: server)
    }
}

struct TVAlbumDetail: View {
    let album: PlexMetadata
    @Environment(TVModel.self) private var model
    @Environment(TVPlayer.self) private var player
    @State private var tracks: [PlexMetadata] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                HStack(alignment: .top, spacing: 60) {
                    TVCover(url: model.imageURL(album.thumb, size: 1024), title: album.title)
                        .frame(width: 460, height: 460)
                    VStack(alignment: .leading, spacing: 20) {
                        Text(album.title).font(.system(size: 54, weight: .bold, design: .serif))
                        Text(album.parentTitle ?? "").font(.title2).foregroundStyle(.secondary)
                        HStack(spacing: 24) {
                            Button { play(tracks, from: 0) } label: { Label("Play", systemImage: "play.fill") }
                            Button { play(tracks.shuffled(), from: 0) } label: { Label("Shuffle", systemImage: "shuffle") }
                        }
                        .disabled(tracks.isEmpty)
                    }
                }
                ForEach(Array(tracks.enumerated()), id: \.element.ratingKey) { offset, track in
                    Button { play(tracks, from: offset) } label: {
                        HStack {
                            Text("\(track.index ?? offset + 1)").foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
                            Text(track.title).lineLimit(1)
                            Spacer()
                            Text(TimeFormat.clock(track.seconds)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(60)
        }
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

                VStack(alignment: .leading, spacing: 24) {
                    if let index = player.currentChapterIndex {
                        Text("CHAPTER \(index + 1) OF \(player.chapters.count)")
                            .font(.callout.weight(.bold)).foregroundStyle(.secondary)
                    }
                    Text(player.currentChapter?.title ?? player.current?.title ?? "")
                        .font(.system(size: 56, weight: .bold)).lineLimit(2)
                    Text(player.currentChapter != nil
                         ? [player.current?.title, player.current?.subtitle].compactMap { $0 }.joined(separator: " · ")
                         : (player.current?.subtitle ?? ""))
                        .font(.title2).foregroundStyle(.secondary)
                    ProgressView(value: min(player.position, max(player.duration, 1)), total: max(player.duration, 1))
                        .tint(TVTheme.cream)
                    HStack {
                        Text(TimeFormat.clock(player.position))
                        Spacer()
                        Text("-" + TimeFormat.clock(max(0, player.duration - player.position)))
                    }
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    HStack(spacing: 30) {
                        Button { player.previous() } label: { Image(systemName: "backward.end.fill") }
                        Button { player.skip(by: -15) } label: { Image(systemName: "gobackward.15") }
                        Button { player.togglePlayPause() } label: {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").frame(width: 50)
                        }
                        Button { player.skip(by: 30) } label: { Image(systemName: "goforward.30") }
                        Button { player.next() } label: { Image(systemName: "forward.end.fill") }
                    }
                    .font(.title)
                }
            }
            .padding(80)
        }
        .onPlayPauseCommand { player.togglePlayPause() }
    }
}

// MARK: - Settings

struct TVSettingsTab: View {
    @Environment(TVModel.self) private var model
    @Environment(TVPlayer.self) private var player

    var body: some View {
        NavigationStack {
            List {
                Section("Plex") {
                    LabeledContent("Server", value: model.server?.name ?? "—")
                    Button("Change Server") { model.changeServer() }
                    Button("Change Libraries") { model.changeLibraries() }
                    Button("Refresh Library") { Task { await model.refresh() } }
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
