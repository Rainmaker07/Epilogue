import SwiftUI

enum MusicTab: Hashable {
    case home, library, playlists, settings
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
                    Tab("Home", systemImage: "house", value: MusicTab.home) {
                        NavigationStack { MusicHomeView().musicRoutes() }
                    }
                    Tab("Library", systemImage: "music.note.house", value: MusicTab.library) {
                        NavigationStack { MusicLibraryView().musicRoutes() }
                    }
                    Tab("Playlists", systemImage: "music.note.list", value: MusicTab.playlists) {
                        NavigationStack { PlaylistsView().musicRoutes() }
                    }
                    Tab("Settings", systemImage: "gearshape", value: MusicTab.settings) {
                        MusicSettingsView(embedded: true)
                    }
                }
                .playerChrome()
            }
        }
        .environment(\.coverSymbol, "music.note")
        .task { await model.music.loadIfNeeded() }
    }
}

struct MusicSetupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<String> = []

    var body: some View {
        List {
            Section {
                ForEach(model.music.sections) { section in
                    Button {
                        if chosen.contains(section.key) { chosen.remove(section.key) } else { chosen.insert(section.key) }
                    } label: {
                        HStack {
                            Label(section.title, systemImage: "music.note.house.fill")
                                .font(.ui(.headline))
                            Spacer()
                            Image(systemName: chosen.contains(section.key) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(chosen.contains(section.key) ? Color.accentColor : .secondary)
                        }
                        .padding(.vertical, 6)
                    }
                    .foregroundStyle(.primary)
                }
            } header: {
                Text(model.server?.name ?? "")
            } footer: {
                Text("Choose one or more Plex libraries that hold your music. Several libraries are combined into one. They can be different from your audiobook libraries.")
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
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Use Selected") {
                    let picked = model.music.sections.filter { chosen.contains($0.key) }
                    Task { await model.music.select(picked) }
                    dismiss()
                }
                .disabled(chosen.isEmpty)
            }
        }
        .task {
            chosen = Set(model.music.sectionIDs)
            await model.music.loadSections()
        }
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
        modifier(DownloadIndicator())
            .navigationDestination(for: MusicRoute.self) { MusicRouteDestination(route: $0).modifier(DownloadIndicator()) }
    }
}
