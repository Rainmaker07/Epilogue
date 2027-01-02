import SwiftUI

struct MusicHomeView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    var body: some View {
        let music = model.music
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                OfflineBanner()
                AlbumShelf(title: "Recently Played", albums: music.recentlyPlayed)
                AlbumShelf(title: "Recently Added", albums: music.recentlyAdded)
                if !music.playlists.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Playlists")
                            .font(.display(.title2, .bold))
                            .padding(.horizontal, 20)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 16) {
                                ForEach(music.playlists.prefix(12), id: \.ratingKey) { playlist in
                                    NavigationLink(value: MusicRoute.playlist(playlist.ratingKey)) {
                                        VStack(alignment: .leading, spacing: 8) {
                                            PlaylistCover(playlist: playlist, title: playlist.title)
                                                .shadow(color: .black.opacity(0.22), radius: 10, y: 6)
                                            VStack(alignment: .leading, spacing: 2) {
                                                LongTitle(text: playlist.title).font(.ui(.subheadline, .semibold))
                                                PlaylistLibraryName(playlist: playlist)
                                                    .font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(1)
                                            }
                                        }
                                        .frame(width: 150)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .contentMargins(.horizontal, 20, for: .scrollContent)
                    }
                }
                AlbumShelf(title: "Favourite Albums", albums: music.favouriteAlbums)
                AlbumShelf(title: "Downloaded", albums: music.albums.filter { model.downloads.isDownloaded(music.albumKey($0.ratingKey)) })
            }
            .padding(.vertical, 12)
        }
        .navigationTitle("Home")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { ModePill(mode: .music) }
            ToolbarItem(placement: .topBarTrailing) { StatsPill() }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Artists, albums, songs, playlists")
        .overlay { if !query.trimmingCharacters(in: .whitespaces).isEmpty { MusicSearchView(query: $query) } }
        .refreshable { await model.music.refresh() }
        .overlay {
            if music.albums.isEmpty {
                if music.isLoading {
                    ProgressView("Loading your music…")
                } else {
                    ContentUnavailableView(
                        "No music yet",
                        systemImage: "music.note",
                        description: Text("Add music to your Plex library, then pull to refresh.")
                    )
                }
            }
        }
    }
}

struct MusicLibraryView: View {
    enum Part: String, CaseIterable, Identifiable {
        case artists = "Artists", albums = "Albums", songs = "Songs", favourites = "Favourites", downloaded = "Downloaded"
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @Environment(MusicEngine.self) private var music
    @State private var part: Part = .albums

    var body: some View {
        VStack(spacing: 0) {
            Picker("Browse", selection: $part) {
                ForEach(Part.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.bottom, 8)

            switch part {
            case .artists: artists
            case .albums: ScrollView { AlbumGrid(albums: model.music.albums).padding(.vertical) }
            case .songs: songs(model.music.tracks)
            case .favourites: favourites
            case .downloaded: downloaded
            }
        }
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: part) {
            if part != .artists && part != .albums { await model.music.loadTracks() }
        }
        .refreshable { await model.music.refresh() }
    }

    private var artists: some View {
        List(model.music.artists, id: \.ratingKey) { artist in
            NavigationLink(value: MusicRoute.artist(artist.ratingKey)) {
                HStack(spacing: 14) {
                    AuthorAvatar(url: model.imageURL(artist.thumb, size: 160), name: artist.title, size: 50)
                    Text(artist.title).font(.ui(.headline))
                }
                .padding(.vertical, 2)
            }
        }
        .listStyle(.plain)
    }

    private func songs(_ items: [PlexMetadata]) -> some View {
        List {
            ForEach(Array(items.enumerated()), id: \.element.ratingKey) { offset, item in
                Button {
                    music.play(items.map(MusicTrack.init), startAt: offset)
                } label: {
                    TrackRow(track: MusicTrack(item), showArt: true)
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .overlay {
            if model.music.isLoadingTracks && items.isEmpty { ProgressView("Loading songs…") }
        }
    }

    private var downloaded: some View {
        let keys = Set(model.downloads.entries.filter { $0.value.completed }.keys)
        let albums = model.music.albums.filter { keys.contains(model.music.albumKey($0.ratingKey)) }
        let playlists = model.music.playlists.filter { keys.contains(model.music.playlistKey($0.ratingKey)) }
        let songs = model.music.tracks.filter { keys.contains(model.music.songKey($0.ratingKey)) }
        return List {
            if !albums.isEmpty {
                Section("Albums") {
                    ForEach(albums, id: \.ratingKey) { album in
                        NavigationLink(value: MusicRoute.album(album.ratingKey)) {
                            HStack(spacing: 12) {
                                CoverView(url: model.imageURL(album.thumb, size: 120), title: "", cornerRadius: 6)
                                    .frame(width: 44, height: 44)
                                VStack(alignment: .leading) {
                                    LongTitle(text: album.title)
                                    Text(album.parentTitle ?? "").font(.ui(.caption)).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            if !playlists.isEmpty {
                Section("Playlists") {
                    ForEach(playlists, id: \.ratingKey) { playlist in
                        NavigationLink(value: MusicRoute.playlist(playlist.ratingKey)) {
                            Label(playlist.title, systemImage: "music.note.list")
                        }
                    }
                }
            }
            if !songs.isEmpty {
                Section("Songs") {
                    ForEach(Array(songs.enumerated()), id: \.element.ratingKey) { offset, item in
                        Button {
                            music.play(songs.map(MusicTrack.init), startAt: offset)
                        } label: {
                            TrackRow(track: MusicTrack(item), showArt: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if albums.isEmpty && playlists.isEmpty && songs.isEmpty {
                ContentUnavailableView("Nothing downloaded", systemImage: "arrow.down.circle",
                                       description: Text("Download albums, playlists or single songs to play them offline."))
            }
        }
    }

    private var favourites: some View {
        let albums = model.music.favouriteAlbums
        let tracks = model.music.favouriteTracks
        return List {
            if !albums.isEmpty {
                Section("Albums") {
                    ForEach(albums, id: \.ratingKey) { album in
                        NavigationLink(value: MusicRoute.album(album.ratingKey)) {
                            HStack(spacing: 12) {
                                CoverView(url: model.imageURL(album.thumb, size: 120), title: "", cornerRadius: 6)
                                    .frame(width: 48, height: 48)
                                VStack(alignment: .leading) {
                                    LongTitle(text: album.title)
                                    Text(album.parentTitle ?? "").font(.ui(.caption)).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            if !tracks.isEmpty {
                Section("Songs") {
                    ForEach(Array(tracks.enumerated()), id: \.element.ratingKey) { offset, item in
                        Button {
                            music.play(tracks.map(MusicTrack.init), startAt: offset)
                        } label: {
                            TrackRow(track: MusicTrack(item), showArt: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if albums.isEmpty && tracks.isEmpty {
                if model.music.isLoadingTracks {
                    ProgressView()
                } else {
                    ContentUnavailableView(
                        "No favourites yet",
                        systemImage: "heart",
                        description: Text("Tap the heart on a song or album. Favourites are saved to Plex as 5-star ratings.")
                    )
                }
            }
        }
    }
}

struct PlaylistsView: View {
    @Environment(AppModel.self) private var model
    @State private var creating = false
    @State private var newName = ""

    var body: some View {
        List(model.music.playlists, id: \.ratingKey) { playlist in
            NavigationLink(value: MusicRoute.playlist(playlist.ratingKey)) {
                HStack(spacing: 14) {
                    PlaylistCover(playlist: playlist, size: 160, cornerRadius: 8)
                        .frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        LongTitle(text: playlist.title).font(.ui(.headline))
                        HStack(spacing: 0) {
                            Text("\(playlist.leafCount ?? 0) song\(playlist.leafCount == 1 ? "" : "s")\(playlist.smart == true ? " · Smart" : "")")
                            PlaylistLibraryName(playlist: playlist, prefix: " · ")
                        }
                        .font(.ui(.subheadline))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .listStyle(.plain)
        .navigationTitle("Playlists")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { creating = true } label: { Image(systemName: "plus") }
            }
        }
        .alert("New Playlist", isPresented: $creating) {
            TextField("Name", text: $newName)
            Button("Create") {
                let name = newName.trimmingCharacters(in: .whitespaces)
                newName = ""
                guard !name.isEmpty else { return }
                Task { await model.music.createPlaylist(title: name, tracks: []) }
            }
            Button("Cancel", role: .cancel) { newName = "" }
        }
        .overlay {
            if model.music.playlists.isEmpty {
                ContentUnavailableView(
                    "No playlists",
                    systemImage: "music.note.list",
                    description: Text("Create one here, or from any song's menu with Add to Playlist.")
                )
            }
        }
        .refreshable { await model.music.loadPlaylists() }
    }
}

struct MusicSearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(MusicEngine.self) private var music
    @Binding var query: String
    @State private var hubs: [PlexHub] = []
    @State private var usingLocal = false
    @State private var searching = false

    /// Offline (or if the server search fails) search runs over the saved library.
    private func localItems(_ type: String) -> [PlexMetadata] {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2 else { return [] }
        func hit(_ item: PlexMetadata) -> Bool {
            [item.title, item.parentTitle, item.grandparentTitle, item.originalTitle]
                .contains { $0?.localizedStandardContains(text) == true }
        }
        let library = model.music
        switch type {
        case "artist": return library.artists.filter { $0.title.localizedStandardContains(text) }.prefix(20).map { $0 }
        case "album": return library.albums.filter(hit).prefix(20).map { $0 }
        case "track": return library.tracks.filter(hit).prefix(30).map { $0 }
        case "playlist": return library.playlists.filter { $0.title.localizedStandardContains(text) }
        default: return []
        }
    }

    private func items(_ type: String) -> [PlexMetadata] {
        // Playlists always come from the filtered list: the server's results include audiobook playlists.
        if !model.isOnline || usingLocal || type == "playlist" { return localItems(type) }
        return hubs.filter { $0.type == type }.flatMap(\.metadata)
    }

    var body: some View {
        let artists = items("artist"), albums = items("album"), tracks = items("track"), playlists = items("playlist")
        List {
            if !artists.isEmpty {
                Section("Artists") {
                    ForEach(artists, id: \.ratingKey) { artist in
                        NavigationLink(value: MusicRoute.artist(artist.ratingKey)) {
                            HStack(spacing: 12) {
                                AuthorAvatar(url: model.imageURL(artist.thumb, size: 120), name: artist.title, size: 40)
                                Text(artist.title)
                            }
                        }
                    }
                }
            }
            if !albums.isEmpty {
                Section("Albums") {
                    ForEach(albums, id: \.ratingKey) { album in
                        NavigationLink(value: MusicRoute.album(album.ratingKey)) {
                            HStack(spacing: 12) {
                                CoverView(url: model.imageURL(album.thumb, size: 120), title: "", cornerRadius: 6)
                                    .frame(width: 44, height: 44)
                                VStack(alignment: .leading) {
                                    LongTitle(text: album.title)
                                    Text(album.parentTitle ?? "").font(.ui(.caption)).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            if !tracks.isEmpty {
                Section("Songs") {
                    ForEach(Array(tracks.enumerated()), id: \.element.ratingKey) { offset, item in
                        Button {
                            music.play(tracks.map(MusicTrack.init), startAt: offset)
                        } label: {
                            TrackRow(track: MusicTrack(item), showArt: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if !playlists.isEmpty {
                Section("Playlists") {
                    ForEach(playlists, id: \.ratingKey) { playlist in
                        NavigationLink(value: MusicRoute.playlist(playlist.ratingKey)) {
                            Label(playlist.title, systemImage: "music.note.list")
                        }
                    }
                }
            }
        }
        .background(Color(.systemBackground))
        .task(id: query) {
            let text = query.trimmingCharacters(in: .whitespaces)
            guard text.count >= 2 else { hubs = []; searching = false; return }
            searching = true
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }        // more was typed: the next search takes over
            defer { if !Task.isCancelled { searching = false } }
            guard let server = model.server, model.isOnline else { return }
            var found: [PlexHub] = []
            var succeeded = false
            for id in model.music.sectionIDs {
                if let part = try? await server.search(text, section: id) { found += part; succeeded = true }
            }
            guard !Task.isCancelled else { return }
            if succeeded {
                hubs = found
                usingLocal = false
            } else {
                usingLocal = true
            }
            if model.music.tracks.isEmpty { await model.music.loadTracks() }
        }
        .overlay {
            if query.count >= 2, artists.isEmpty, albums.isEmpty, tracks.isEmpty, playlists.isEmpty {
                if searching { ProgressView() } else { ContentUnavailableView.search(text: query) }
            }
        }
    }
}
