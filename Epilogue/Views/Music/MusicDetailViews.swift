import SwiftUI

private func sortedTracks(_ items: [PlexMetadata]) -> [PlexMetadata] {
    items.filter { $0.part != nil }
        .sorted { ($0.parentIndex ?? 1, $0.index ?? 0) < ($1.parentIndex ?? 1, $1.index ?? 0) }
}

struct AlbumDetailView: View {
    let albumID: String
    @Environment(AppModel.self) private var model
    @Environment(MusicEngine.self) private var music
    @State private var items: [PlexMetadata] = []
    @State private var loaded = false

    var body: some View {
        if let album = model.music.album(albumID) {
            let tracks = items.map(MusicTrack.init)
            ScrollView {
                VStack(spacing: 22) {
                    CoverView(url: model.imageURL(album.thumb, size: 800), title: album.title, cornerRadius: 14)
                        .frame(maxWidth: 260)
                        .shadow(color: .black.opacity(0.35), radius: 24, y: 14)
                        .padding(.top, 12)
                    VStack(spacing: 6) {
                        Text(album.title)
                            .font(.display(.title, .bold))
                            .multilineTextAlignment(.center)
                        if let artistID = album.parentRatingKey {
                            NavigationLink(value: MusicRoute.artist(artistID)) {
                                Text(album.parentTitle ?? "").font(.ui(.headline)).foregroundStyle(.tint)
                            }
                            .buttonStyle(.plain)
                        }
                        Text(subtitle(album, tracks: tracks)).font(.ui(.subheadline)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal)

                    HStack(spacing: 12) {
                        Button { music.play(tracks, startAt: 0, shuffled: false) } label: {
                            Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        .buttonStyle(.glassProminent)
                        Button { if !tracks.isEmpty { music.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffled: true) } } label: {
                            Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        .buttonStyle(.glass)
                        MusicDownloadButton(key: model.music.albumKey(albumID), title: album.title) {
                            try await model.server?.cachedChildren(albumID) ?? []
                        }
                        HeartButton(id: albumID, rating: album.userRating).font(.ui(.title3))
                    }
                    .controlSize(.large)
                    .padding(.horizontal, 20)
                    .disabled(tracks.isEmpty)

                    trackList(tracks)
                    if let summary = album.summary?.nonEmpty {
                        Text(summary).font(.ui(.footnote)).foregroundStyle(.secondary).padding(.horizontal, 20)
                    }
                }
                .padding(.bottom, 32)
            }
            .navigationBarTitleDisplayMode(.inline)
            .task(id: albumID) {
                guard !loaded else { return }
                // Saved copy first, then the server; the song list from the library cache is the last resort.
                if let cached = try? await model.server?.cachedChildren(albumID, preferCache: true) { items = sortedTracks(cached) }
                else { items = sortedTracks(model.music.tracks(inAlbum: albumID)) }
                loaded = true
                if let children = try? await model.server?.cachedChildren(albumID) { items = sortedTracks(children) }
            }
            .overlay { if !loaded { ProgressView() } }
        } else {
            ContentUnavailableView("Album not found", systemImage: "square.stack")
        }
    }

    private func subtitle(_ album: PlexMetadata, tracks: [MusicTrack]) -> String {
        var parts: [String] = []
        if let year = album.year { parts.append(String(year)) }
        if !tracks.isEmpty { parts.append(tracks.count == 1 ? "1 song" : "\(tracks.count) songs") }
        let total = tracks.reduce(0) { $0 + $1.duration }
        if total > 0 { parts.append(TimeFormat.duration(total)) }
        return parts.joined(separator: " · ")
    }

    private func trackList(_ tracks: [MusicTrack]) -> some View {
        let discs = Set(tracks.compactMap(\.discNumber)).count
        return LazyVStack(spacing: 0) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { offset, track in
                if discs > 1, offset == 0 || track.discNumber != tracks[offset - 1].discNumber {
                    Text("Disc \(track.discNumber ?? 1)")
                        .font(.ui(.footnote, .semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 12)
                        .padding(.horizontal, 20)
                }
                Button {
                    music.play(tracks, startAt: offset)
                } label: {
                    TrackRow(track: track, number: track.trackNumber ?? offset + 1)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 20)
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 58)
            }
        }
    }
}

struct ArtistDetailView: View {
    let artistID: String
    @Environment(AppModel.self) private var model
    @Environment(MusicEngine.self) private var music
    @State private var bioExpanded = false

    var body: some View {
        if let artist = model.music.artist(artistID) {
            ScrollView {
                VStack(spacing: 20) {
                    AuthorAvatar(url: model.imageURL(artist.thumb, size: 400), name: artist.title, size: 150)
                        .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
                        .padding(.top, 8)
                    Text(artist.title)
                        .font(.display(.largeTitle, .bold))
                        .multilineTextAlignment(.center)
                    HStack(spacing: 12) {
                        Button { Task { await playAll(shuffled: false) } } label: {
                            Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        .buttonStyle(.glassProminent)
                        Button { Task { await playAll(shuffled: true) } } label: {
                            Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        .buttonStyle(.glass)
                    }
                    .controlSize(.large)
                    .padding(.horizontal, 20)
                    if let bio = artist.summary?.nonEmpty {
                        Text(bio)
                            .font(.ui(.body))
                            .foregroundStyle(.secondary)
                            .lineLimit(bioExpanded ? nil : 4)
                            .onTapGesture { withAnimation { bioExpanded.toggle() } }
                            .padding(.horizontal)
                    }
                    AlbumGrid(albums: model.music.albums(by: artistID))
                }
                .padding(.bottom, 32)
            }
            .navigationBarTitleDisplayMode(.inline)
        } else {
            ContentUnavailableView("Artist not found", systemImage: "person.crop.circle.badge.questionmark")
        }
    }

    private func playAll(shuffled: Bool) async {
        guard let server = model.server, let leaves = try? await server.cachedAllLeaves(artistID) else { return }
        // Album after album, in the order shown here; within an album by disc and number.
        let albumIDs = model.music.albums(by: artistID).map(\.ratingKey)
        let byAlbum = Dictionary(grouping: leaves, by: { $0.parentRatingKey ?? "" })
        let others = byAlbum.keys.filter { !albumIDs.contains($0) }.sorted()
        let ordered = (albumIDs + others).flatMap { sortedTracks(byAlbum[$0] ?? []) }
        let tracks = ordered.map(MusicTrack.init)
        guard !tracks.isEmpty else { return }
        music.play(tracks, startAt: shuffled ? Int.random(in: 0..<tracks.count) : 0, shuffled: shuffled)
    }
}

struct PlaylistDetailView: View {
    let playlistID: String
    @Environment(AppModel.self) private var model
    @Environment(MusicEngine.self) private var music
    @Environment(\.dismiss) private var dismiss
    @State private var items: [PlexMetadata] = []
    @State private var loaded = false
    @State private var confirmDelete = false

    var body: some View {
        if let playlist = model.music.playlist(playlistID) {
            let tracks = items.map(MusicTrack.init)
            List {
                Section {
                    VStack(spacing: 14) {
                        CoverView(url: model.imageURL(playlist.composite, size: 600), title: playlist.title, cornerRadius: 14)
                            .frame(maxWidth: 220)
                            .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
                        Text(playlist.title)
                            .font(.display(.title, .bold))
                            .multilineTextAlignment(.center)
                        Text("\(tracks.count) songs · \(TimeFormat.duration(tracks.reduce(0) { $0 + $1.duration }))")
                            .font(.ui(.subheadline))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            Button { music.play(tracks, startAt: 0, shuffled: false) } label: {
                                Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity).padding(.vertical, 6)
                            }
                            .buttonStyle(.glassProminent)
                            Button { if !tracks.isEmpty { music.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffled: true) } } label: {
                                Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity).padding(.vertical, 6)
                            }
                            .buttonStyle(.glass)
                            MusicDownloadButton(key: model.music.playlistKey(playlistID), title: playlist.title) {
                                try await model.server?.cachedPlaylistItems(playlistID) ?? []
                            }
                        }
                        .controlSize(.large)
                        .disabled(tracks.isEmpty)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Section {
                    ForEach(Array(tracks.enumerated()), id: \.offset) { offset, track in
                        Button {
                            music.play(tracks, startAt: offset)
                        } label: {
                            TrackRow(track: track, showArt: true)
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            if playlist.smart != true, let itemID = track.playlistItemID {
                                Button(role: .destructive) {
                                    Task {
                                        await model.music.remove(itemID: itemID, fromPlaylist: playlistID)
                                        await load()
                                    }
                                } label: { Label("Remove", systemImage: "minus.circle") }
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if playlist.smart != true {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button(role: .destructive) { confirmDelete = true } label: { Label("Delete Playlist", systemImage: "trash") }
                        } label: { Image(systemName: "ellipsis") }
                    }
                }
            }
            .confirmationDialog("Delete this playlist?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    Task {
                        await model.music.deletePlaylist(playlistID)
                        dismiss()
                    }
                }
            } message: {
                Text("Songs stay in your library.")
            }
            .task(id: playlistID) { await load() }
            .overlay { if !loaded { ProgressView() } }
        } else {
            ContentUnavailableView("Playlist not found", systemImage: "music.note.list")
        }
    }

    private func load() async {
        if let cached = try? await model.server?.cachedPlaylistItems(playlistID, preferCache: true) {
            items = cached.filter { $0.part != nil }
            loaded = true
        }
        if let fetched = try? await model.server?.cachedPlaylistItems(playlistID) { items = fetched.filter { $0.part != nil } }
        loaded = true
    }
}
