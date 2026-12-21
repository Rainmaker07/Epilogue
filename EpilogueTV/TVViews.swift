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
                Text(item.title).font(.callout.weight(.semibold)).lineLimit(1)
                Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
                        HStack(spacing: 24) {
                            Button { model.toggleReadingList(book) } label: {
                                Label(model.isInReadingList(book) ? "Remove from Reading List" : "Reading List",
                                      systemImage: model.isInReadingList(book) ? "bookmark.slash" : "bookmark")
                            }
                            Button { Task { await model.setFinished(book, !model.isFinished(book)) } } label: {
                                Label(model.isFinished(book) ? "Mark as Unplayed" : "Mark as Finished",
                                      systemImage: model.isFinished(book) ? "arrow.uturn.backward" : "checkmark.circle")
                            }
                        }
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
                thumb: book.thumb, isBook: true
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
                    .font(.system(size: 50, weight: .bold, design: .serif))
                    .lineLimit(2)
                Text(album.parentTitle ?? "")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(TVTheme.cream.opacity(0.85))
                if !summary.isEmpty {
                    Text(summary).font(.callout).foregroundStyle(.secondary)
                }
                HStack(spacing: 20) {
                    Button { play(tracks, from: 0) } label: {
                        Label("Play", systemImage: "play.fill").font(.title3.weight(.semibold))
                    }
                    Button { play(tracks.shuffled(), from: 0) } label: {
                        Label("Shuffle", systemImage: "shuffle").font(.title3.weight(.semibold))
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
                            .font(.title3)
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
                    .font(.title3)
                }
            }
            .padding(80)
        }
        .onPlayPauseCommand { player.togglePlayPause() }
        .sheet(isPresented: $showQueue) { TVQueueView() }
        .sheet(isPresented: $showLyrics) { TVLyricsView() }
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
