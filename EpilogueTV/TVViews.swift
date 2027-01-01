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
            // Room to scroll the last row out from under the bar.
            .contentMargins(.bottom, player.current != nil ? 150 : 0, for: .scrollContent)
        }
        .overlay(alignment: .bottom) {
            if !player.showsNowPlaying { TVNowBar().padding(.bottom, 30) }
        }
        .fullScreenCover(isPresented: $player.showsNowPlaying) { TVNowPlayingView() }
        .tvAlert($player.errorMessage, when: !player.showsNowPlaying)
        .tvAlert(Binding(get: { model.errorMessage }, set: { model.errorMessage = $0 }), when: !player.showsNowPlaying)
    }
}

/// Covers already fetched, so browsing back and forth doesn't load them again.
@MainActor
private enum TVImages {
    static let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 200_000_000
        return cache
    }()

    static func load(_ url: URL) async -> UIImage? {
        if let image = cache.object(forKey: url as NSURL) { return image }
        guard let data = try? await PlexHTTP.send(URLRequest(url: url)), let decoded = UIImage(data: data) else { return nil }
        let image = await decoded.byPreparingForDisplay() ?? decoded
        let pixels = image.size.width * image.scale * image.size.height * image.scale
        cache.setObject(image, forKey: url as NSURL, cost: Int(pixels * 4))
        return image
    }
}

struct TVCover: View {
    let url: URL?
    let title: String
    @State private var loaded: (url: URL, image: UIImage)?

    private var image: UIImage? {
        guard let url else { return nil }
        return TVImages.cache.object(forKey: url as NSURL) ?? (loaded?.url == url ? loaded?.image : nil)
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [.brown.opacity(0.6), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                    Text(title).font(.ui(.headline)).multilineTextAlignment(.center).padding()
                }
            }
        }
        .task(id: url) {
            if let url, let image = await TVImages.load(url) { loaded = (url, image) }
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
                    .tvFocusRing()
                LongTitle(text: item.title).font(.ui(.callout, .semibold))
                Text(caption).font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: 260)
        }
        .buttonStyle(TVCoverStyle())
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
            .tvFocusRing(radius: 28)
        }
        .buttonStyle(TVCoverStyle())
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
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 40, alignment: .top)], alignment: .leading, spacing: 50) {
                ForEach(items) { TVCoverButton(item: $0, music: true) }
            }
            .padding(60)
        }
        .overlay { if items.isEmpty { ContentUnavailableView(title, systemImage: "books.vertical", description: Text(emptyMessage)) } }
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
                Text("This is the setting for all music. Songs and albums can have their own, from the player.")
            }
            Section("Bands") {
                ForEach(0..<10, id: \.self) { band in
                    HStack(spacing: 24) {
                        Text(label(EQParams.frequencies[band]))
                        Spacer()
                        Button { eq.setGain(band, max(-12, eq.general[band] - 0.5)) } label: { Image(systemName: "minus") }
                        Text(String(format: "%+.1f dB", eq.general[band])).monospacedDigit().frame(width: 150)
                        Button { eq.setGain(band, min(12, eq.general[band] + 0.5)) } label: { Image(systemName: "plus") }
                    }
                }
            }
        }
        .navigationTitle("Equalizer")
    }
}
