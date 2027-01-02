import SwiftUI

/// A playlist's picture. Plex's automatic ones ("❤️ Tracks", "Fresh ❤️") get the first song's cover, tilted,
/// on a background in its colour; playlists you made keep the picture Plex gives them.
struct PlaylistCover: View {
    let playlist: PlexMetadata
    var size: Int = 400
    var cornerRadius: CGFloat = 10
    /// Shown under the note when there is no picture.
    var title = ""
    @Environment(AppModel.self) private var model
    @State private var thumb: String?
    @State private var image: UIImage?

    var body: some View {
        if playlist.smart == true {
            tilted
        } else {
            CoverView(url: model.imageURL(playlist.composite, size: size), title: title, cornerRadius: cornerRadius)
        }
    }

    private var symbol: String {
        if playlist.title.localizedCaseInsensitiveContains("fresh") { return "sparkles" }
        return playlist.title.contains("\u{2764}") ? "heart.fill" : "music.note.list"
    }

    private var tilted: some View {
        let tint = image.map(CoverColor.from) ?? .neutral
        return Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                GeometryReader { geometry in
                    let side = geometry.size.width
                    ZStack(alignment: .topLeading) {
                        tint.color.overlay(LinearGradient(colors: [.clear, .black.opacity(0.45)],
                                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                        Group {
                            if let image {
                                Image(uiImage: image).resizable().scaledToFill()
                            } else {
                                Color.white.opacity(0.1)
                            }
                        }
                        .frame(width: side * 0.57, height: side * 0.57)
                        .clipShape(RoundedRectangle(cornerRadius: side * 0.05, style: .continuous))
                        .shadow(color: .black.opacity(0.5), radius: side * 0.06, y: side * 0.05)
                        .rotationEffect(.degrees(-7))
                        .offset(x: side * 0.12, y: side * 0.13)
                        Image(systemName: symbol)
                            .font(.system(size: side * 0.16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                            .padding(side * 0.08)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .accessibilityHidden(true)
            .task(id: "\(playlist.ratingKey)-\(playlist.updatedAt ?? 0)-\(playlist.leafCount ?? 0)") { await load() }
    }

    /// The saved song list first, so the picture is there at once and offline; then the server's.
    private func load() async {
        guard let server = model.server else { return }
        if let saved = await server.cachedItemsAsync("playlist-\(playlist.ratingKey)") { await show(saved.first) }
        if let fresh = try? await server.cachedPlaylistItems(playlist.ratingKey) { await show(fresh.first) }
    }

    private func show(_ song: PlexMetadata?) async {
        guard let path = song?.parentThumb ?? song?.thumb ?? song?.grandparentThumb, path != thumb,
              let url = model.imageURL(path, size: size),
              let loaded = await ImagePipeline.shared.image(for: url) else { return }
        thumb = path
        image = loaded
    }
}

/// When two playlists have the same name, says which library each one's songs are from.
struct PlaylistLibraryName: View {
    let playlist: PlexMetadata
    var prefix = ""
    @Environment(AppModel.self) private var model
    @State private var name: String?

    var body: some View {
        Group {
            if let name { Text(prefix + name) }
        }
        .task(id: "\(playlist.ratingKey)-\(playlist.leafCount ?? 0)") {
            let music = model.music
            guard music.playlists.filter({ $0.title == playlist.title }).count > 1, let server = model.server,
                  let section = (try? await server.cachedPlaylistItems(playlist.ratingKey, preferCache: true))?.first?.librarySectionID,
                  let index = music.sectionIDs.firstIndex(of: section), music.sectionTitles.indices.contains(index) else {
                name = nil
                return
            }
            name = music.sectionTitles[index]
        }
    }
}
