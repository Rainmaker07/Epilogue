import SwiftUI

struct AlbumTile: View {
    let album: PlexMetadata
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CoverView(url: model.imageURL(album.thumb, size: 400), title: album.title)
                .shadow(color: .black.opacity(0.22), radius: 10, y: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title).font(.ui(.subheadline, .semibold)).lineLimit(1)
                Text(album.parentTitle ?? "").font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }
}

struct AlbumShelf: View {
    let title: String
    let albums: [PlexMetadata]

    var body: some View {
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.display(.title2, .bold))
                    .padding(.horizontal, 20)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(albums, id: \.ratingKey) { album in
                            NavigationLink(value: MusicRoute.album(album.ratingKey)) {
                                AlbumTile(album: album).frame(width: 150)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .contentMargins(.horizontal, 20, for: .scrollContent)
            }
        }
    }
}

struct AlbumGrid: View {
    let albums: [PlexMetadata]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 18)], spacing: 24) {
            ForEach(albums, id: \.ratingKey) { album in
                NavigationLink(value: MusicRoute.album(album.ratingKey)) { AlbumTile(album: album) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal)
    }
}

/// The row of buttons on album, artist and playlist pages: everything is the same height.
enum ActionRowMetrics {
    static let height: CGFloat = 50
}

/// A wide button of that row, with its label on one line.
struct ActionCapsule: ViewModifier {
    var prominent = false

    func body(content: Content) -> some View {
        content
            .font(.ui(.headline))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(prominent ? Color(red: 0.14, green: 0.08, blue: 0.02) : Color.accentColor)
            .frame(maxWidth: .infinity)
            .frame(height: ActionRowMetrics.height)
            .contentShape(Capsule())
            .glassEffect(prominent ? .regular.tint(.accentColor).interactive() : .regular.interactive(), in: Capsule())
    }
}

/// A round button of that row.
struct ActionCircle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(width: ActionRowMetrics.height, height: ActionRowMetrics.height)
            .contentShape(Circle())
            .glassEffect(.regular.interactive(), in: Circle())
    }
}

struct HeartButton: View {
    let id: String
    let rating: Double?
    /// As a round button of an action row.
    var circled = false
    @Environment(AppModel.self) private var model

    var body: some View {
        let favourite = model.music.isFavourite(id, base: rating)
        Button {
            Task { await model.music.setFavourite(id, !favourite) }
        } label: {
            let heart = Image(systemName: favourite ? "heart.fill" : "heart")
                .foregroundStyle(favourite ? Color.pink : circled ? Color.accentColor : Color.primary)
                .contentTransition(.symbolEffect(.replace))
            if circled { heart.modifier(ActionCircle()) } else { heart }
        }
        .sensoryFeedback(.selection, trigger: favourite)
        .accessibilityLabel(favourite ? "Remove from Favourites" : "Add to Favourites")
    }
}

/// A song or album name: wraps onto a second line, or scrolls along one, as chosen under Appearance.
struct LongTitle: View {
    static let scrollKey = "titles.scroll"
    let text: String
    var alignment: Alignment = .leading
    @AppStorage(LongTitle.scrollKey) private var scrolls = false

    var body: some View {
        if scrolls {
            MarqueeText(text, alignment: alignment)
        } else {
            Text(text).lineLimit(2).multilineTextAlignment(alignment == .center ? .center : .leading)
        }
    }
}

struct TrackRow: View {
    let track: MusicTrack
    var number: Int?
    var showArt = false
    @Environment(AppModel.self) private var model
    @Environment(MusicEngine.self) private var music

    var body: some View {
        let isCurrent = music.current?.id == track.id
        HStack(spacing: 12) {
            if let number {
                Text("\(number)")
                    .font(.ui(.subheadline).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 26)
            }
            if showArt {
                CoverView(url: model.imageURL(track.thumb, size: 120), title: "", cornerRadius: 6)
                    .frame(width: 44, height: 44)
            }
            VStack(alignment: .leading, spacing: 2) {
                LongTitle(text: track.title)
                    .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                Text(track.artist).font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if model.music.isFavourite(track.id, base: track.rating) {
                Image(systemName: "heart.fill").font(.ui(.caption)).foregroundStyle(.pink)
            }
            if model.downloads.isDownloaded(track: track.id) {
                Image(systemName: "arrow.down.circle.fill").font(.ui(.caption)).foregroundStyle(.secondary)
                    .accessibilityLabel("Downloaded")
            } else if case .downloading = model.downloads.state(for: model.music.songKey(track.id)) {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Downloading")
            }
            Text(TimeFormat.clock(track.duration))
                .font(.ui(.subheadline).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .trackMenu(track)
    }
}

struct TrackMenu: ViewModifier {
    let track: MusicTrack
    @Environment(AppModel.self) private var model
    @Environment(MusicEngine.self) private var music
    @State private var showPlaylists = false
    @AppStorage("music.downloadQuality") private var quality = 0

    /// Download this one song, or take its own download away again.
    @ViewBuilder private var downloadItem: some View {
        let key = model.music.songKey(track.id)
        switch model.downloads.state(for: key) {
        case .downloaded:
            Button(role: .destructive) { model.downloads.remove(key) } label: {
                Label("Remove Download", systemImage: "trash")
            }
        case .downloading:
            Button { model.downloads.cancel(key) } label: { Label("Cancel Download", systemImage: "xmark.circle") }
        case .notDownloaded, .failed:
            // A song that came with an album or playlist is here already.
            if !model.downloads.isDownloaded(track: track.id) {
                Button { download(key) } label: { Label("Download", systemImage: "arrow.down.circle") }
            }
        }
    }

    private func download(_ key: String) {
        guard let server = model.server else { return }
        let id = track.id
        let title = "\(track.title) · \(track.artist)"
        let quality = quality
        Task {
            await model.downloads.download(key: key, title: title, server: server, quality: quality) {
                try await server.cachedList("/library/metadata/\(id)", suffix: "track-\(id)")
            }
        }
    }

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button { music.playNext([track]) } label: { Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") }
                Button { music.addToQueue([track]) } label: { Label("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") }
                Button { showPlaylists = true } label: { Label("Add to Playlist…", systemImage: "music.note.list") }
                downloadItem
                let favourite = model.music.isFavourite(track.id, base: track.rating)
                Button { Task { await model.music.setFavourite(track.id, !favourite) } } label: {
                    Label(favourite ? "Remove Favourite" : "Favourite", systemImage: favourite ? "heart.slash" : "heart")
                }
            }
            .sheet(isPresented: $showPlaylists) { AddToPlaylistSheet(trackIDs: [track.id]) }
    }
}

extension View {
    func trackMenu(_ track: MusicTrack) -> some View { modifier(TrackMenu(track: track)) }
}

struct AddToPlaylistSheet: View {
    let trackIDs: [String]
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var creating = false
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Button { creating = true } label: { Label("New Playlist…", systemImage: "plus") }
                ForEach(model.music.playlists.filter { $0.smart != true }, id: \.ratingKey) { playlist in
                    Button {
                        Task {
                            await model.music.add(trackIDs, toPlaylist: playlist.ratingKey)
                            dismiss()
                        }
                    } label: {
                        Text(playlist.title)
                    }
                    .foregroundStyle(.primary)
                }
            }
            .navigationTitle("Add to Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .alert("New Playlist", isPresented: $creating) {
                TextField("Name", text: $newName)
                Button("Create") {
                    let name = newName.trimmingCharacters(in: .whitespaces)
                    newName = ""
                    guard !name.isEmpty else { return }
                    Task {
                        await model.music.createPlaylist(title: name, tracks: trackIDs)
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) { newName = "" }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct MusicDownloadButton: View {
    let key: String
    let title: String
    let load: () async throws -> [PlexMetadata]
    @Environment(AppModel.self) private var model
    @AppStorage("music.downloadQuality") private var quality = 0
    @State private var confirmRemoval = false

    var body: some View {
        Button {
            switch model.downloads.state(for: key) {
            case .downloaded: confirmRemoval = true
            case .downloading: model.downloads.cancel(key)
            default:
                guard let server = model.server else { return }
                Task { await model.downloads.download(key: key, title: title, server: server, quality: quality, loadTracks: load) }
            }
        } label: {
            Group {
                switch model.downloads.state(for: key) {
                case .downloaded:
                    Image(systemName: "checkmark.circle.fill")
                case .downloading(let progress):
                    ZStack {
                        Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 3)
                        Circle().trim(from: 0, to: progress)
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Image(systemName: "stop.fill").font(.system(size: 9))
                    }
                    .frame(width: 22, height: 22)
                case .failed:
                    Image(systemName: "exclamationmark.arrow.circlepath")
                case .notDownloaded:
                    Image(systemName: "arrow.down")
                }
            }
            .font(.ui(.title3))
            .foregroundStyle(Color.accentColor)
            .modifier(ActionCircle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.downloads.state(for: key).actionName)
        .confirmationDialog("Remove this download?", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("Remove Download", role: .destructive) { model.downloads.remove(key) }
        }
    }
}
