import SwiftUI

private func sortedTracks(_ items: [PlexMetadata]) -> [PlexMetadata] {
    items.filter { $0.part != nil }
        .sorted { ($0.parentIndex ?? 1, $0.index ?? 0) < ($1.parentIndex ?? 1, $1.index ?? 0) }
}

private extension MusicTrack {
    /// A playlist can hold a song twice; each entry has its own ID.
    var rowID: String { playlistItemID ?? id }
}

struct AlbumDetailView: View {
    let albumID: String
    @Environment(AppModel.self) private var model
    @Environment(MusicEngine.self) private var music
    @State private var items: [PlexMetadata] = []
    @State private var loaded = false
    @State private var addingToPlaylist = false
    @State private var shownArtist: String?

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

                    HStack(spacing: 10) {
                        Button { music.play(tracks, startAt: 0, shuffled: false) } label: {
                            Label("Play", systemImage: "play.fill").modifier(ActionCapsule(prominent: true))
                        }
                        .buttonStyle(.plain)
                        Button { if !tracks.isEmpty { music.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffled: true) } } label: {
                            Label("Shuffle", systemImage: "shuffle").modifier(ActionCapsule())
                        }
                        .buttonStyle(.plain)
                        MusicDownloadButton(key: model.music.albumKey(albumID), title: album.title) {
                            try await model.server?.cachedChildren(albumID) ?? []
                        }
                        HeartButton(id: albumID, rating: album.userRating, circled: true)
                            .buttonStyle(.plain)
                            .font(.ui(.title3))
                    }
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
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { albumMenu(album, tracks: tracks) }
            }
            .sheet(isPresented: $addingToPlaylist) { AddToPlaylistSheet(trackIDs: tracks.map(\.id)) }
            .navigationDestination(item: $shownArtist) { ArtistDetailView(artistID: $0) }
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

    /// What can be done with the whole album.
    private func albumMenu(_ album: PlexMetadata, tracks: [MusicTrack]) -> some View {
        Menu {
            Group {
                Button { music.playNext(tracks) } label: {
                    Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                Button { music.addToQueue(tracks) } label: {
                    Label("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward")
                }
                Button { addingToPlaylist = true } label: { Label("Add to Playlist…", systemImage: "music.note.list") }
            }
            .disabled(tracks.isEmpty)
            if let artistID = album.parentRatingKey {
                Button { shownArtist = artistID } label: { Label("Go to Artist", systemImage: "person") }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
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
                    HStack(spacing: 10) {
                        Button { Task { await playAll(shuffled: false) } } label: {
                            Label("Play", systemImage: "play.fill").modifier(ActionCapsule(prominent: true))
                        }
                        .buttonStyle(.plain)
                        Button { Task { await playAll(shuffled: true) } } label: {
                            Label("Shuffle", systemImage: "shuffle").modifier(ActionCapsule())
                        }
                        .buttonStyle(.plain)
                    }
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
        guard let server = model.server else { return }
        var leaves = (try? await server.cachedAllLeaves(artistID)) ?? []
        // The list of all songs may have them even when this artist's own couldn't be fetched.
        if leaves.isEmpty { leaves = model.music.tracks.filter { $0.grandparentRatingKey == artistID } }
        guard !leaves.isEmpty else {
            model.errorMessage = "Couldn't load this artist's songs. Check the connection and try again."
            return
        }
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
    @State private var renaming = false
    @State private var newName = ""
    @State private var editMode = EditMode.inactive
    /// The last move on its way to Plex, so they arrive one after the other.
    @State private var moving: Task<Void, Never>?

    var body: some View {
        if let playlist = model.music.playlist(playlistID) {
            let tracks = items.map(MusicTrack.init)
            List {
                Section {
                    VStack(spacing: 14) {
                        PlaylistCover(playlist: playlist, size: 600, cornerRadius: 14, title: playlist.title)
                            .frame(maxWidth: 220)
                            .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
                        Text(playlist.title)
                            .font(.display(.title, .bold))
                            .multilineTextAlignment(.center)
                        Text("\(tracks.count) song\(tracks.count == 1 ? "" : "s") · \(TimeFormat.duration(tracks.reduce(0) { $0 + $1.duration }))")
                            .font(.ui(.subheadline))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            Button { music.play(tracks, startAt: 0, shuffled: false) } label: {
                                Label("Play", systemImage: "play.fill").modifier(ActionCapsule(prominent: true))
                            }
                            .buttonStyle(.plain)
                            Button { if !tracks.isEmpty { music.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffled: true) } } label: {
                                Label("Shuffle", systemImage: "shuffle").modifier(ActionCapsule())
                            }
                            .buttonStyle(.plain)
                            MusicDownloadButton(key: model.music.playlistKey(playlistID), title: playlist.title) {
                                try await model.server?.cachedPlaylistItems(playlistID) ?? []
                            }
                        }
                        .disabled(tracks.isEmpty)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Section {
                    ForEach(Array(tracks.enumerated()), id: \.element.rowID) { offset, track in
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
                    .onMove(perform: playlist.smart == true ? nil : { (from: IndexSet, to: Int) in move(from: from, to: to) })
                }
            }
            .listStyle(.plain)
            .environment(\.editMode, $editMode)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if editMode == .active {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { withAnimation { editMode = .inactive } }
                    }
                } else if playlist.smart != true {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                newName = playlist.title
                                renaming = true
                            } label: { Label("Rename", systemImage: "pencil") }
                            Button {
                                withAnimation { editMode = .active }
                            } label: { Label("Reorder Songs", systemImage: "arrow.up.arrow.down") }
                                .disabled(items.count < 2)
                            Button(role: .destructive) { confirmDelete = true } label: { Label("Delete Playlist", systemImage: "trash") }
                        } label: { Image(systemName: "ellipsis") }
                    }
                }
            }
            .alert("Rename Playlist", isPresented: $renaming) {
                TextField("Name", text: $newName)
                Button("Save") { rename(from: playlist.title) }
                Button("Cancel", role: .cancel) {}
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

    private func rename(from old: String) {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != old else { return }
        Task {
            await model.music.renamePlaylist(playlistID, title: name)
            // Only when Plex took it.
            if model.music.playlist(playlistID)?.title == name {
                model.downloads.rename(model.music.playlistKey(playlistID), title: name)
            }
        }
    }

    /// Shows the new order straight away, then tells Plex.
    private func move(from: IndexSet, to: Int) {
        guard let source = from.first else { return }
        var moved = items
        moved.move(fromOffsets: from, toOffset: to)
        let target = to > source ? to - 1 : to
        guard target != source, let itemID = moved[target].playlistItemID else { return }
        let after = target > 0 ? moved[target - 1].playlistItemID : nil
        items = moved
        let previous = moving
        moving = Task {
            await previous?.value
            // Back to what Plex has if it refused.
            let taken = await model.music.move(itemID: itemID, after: after, inPlaylist: playlistID)
            if !taken { await load() }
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
