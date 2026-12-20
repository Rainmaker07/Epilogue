import SwiftUI

enum MusicTab: Hashable {
    case home, library, playlists, search
}

struct MusicTabView: View {
    @Environment(AppModel.self) private var model
    @State private var tab: MusicTab = .home

    var body: some View {
        Group {
            if model.music.sectionID == nil {
                NavigationStack { MusicSetupView() }
            } else {
                TabView(selection: $tab) {
                    Tab("Listen Now", systemImage: "play.circle", value: MusicTab.home) {
                        NavigationStack { MusicHomeView().musicRoutes() }
                    }
                    Tab("Library", systemImage: "music.note.house", value: MusicTab.library) {
                        NavigationStack { MusicLibraryView().musicRoutes() }
                    }
                    Tab("Playlists", systemImage: "music.note.list", value: MusicTab.playlists) {
                        NavigationStack { PlaylistsView().musicRoutes() }
                    }
                    Tab("Search", systemImage: "magnifyingglass", value: MusicTab.search, role: .search) {
                        NavigationStack { MusicSearchView().musicRoutes() }
                    }
                }
                .playerChrome()
            }
        }
        .task { await model.music.loadIfNeeded() }
    }
}

struct MusicSetupView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section {
                ForEach(model.music.sections) { section in
                    Button {
                        Task { await model.music.select(section) }
                    } label: {
                        Label(section.title, systemImage: "music.note.house.fill")
                            .font(.headline)
                            .padding(.vertical, 6)
                    }
                    .foregroundStyle(.primary)
                }
            } header: {
                Text(model.server?.name ?? "")
            } footer: {
                Text("Choose the Plex library that holds your music. It can be a different library from your audiobooks.")
            }
        }
        .overlay {
            if model.music.sections.isEmpty {
                ContentUnavailableView(
                    "No music libraries",
                    systemImage: "music.note.list",
                    description: Text("Create a Music library in Plex for your songs, then pull to refresh.")
                )
            }
        }
        .navigationTitle("Choose Music Library")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { model.setMode(.audiobooks) } label: { Label("Audiobooks", systemImage: "books.vertical") }
            }
        }
        .task { await model.music.loadSections() }
        .refreshable { await model.music.loadSections() }
    }
}

struct MusicRouteDestination: View {
    let route: MusicRoute

    var body: some View {
        switch route {
        case .album(let id): AlbumDetailView(albumID: id)
        case .artist(let id): ArtistDetailView(artistID: id)
        case .playlist(let id): PlaylistDetailView(playlistID: id)
        }
    }
}

extension View {
    func musicRoutes() -> some View {
        navigationDestination(for: MusicRoute.self) { MusicRouteDestination(route: $0) }
    }
}
