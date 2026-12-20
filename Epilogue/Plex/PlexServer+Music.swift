import Foundation

extension PlexServer {
    private var libraryIdentifier: String { "com.plexapp.plugins.library" }

    private func trackURI(_ ids: [String]) -> String {
        "server://\(machineIdentifier)/\(libraryIdentifier)/library/metadata/\(ids.joined(separator: ","))"
    }

    /// Fetches every item of a type in pages, so very large libraries don't time out.
    func allItems(section: String, type: MetadataType, pageSize: Int = 1000) async throws -> [PlexMetadata] {
        var all: [PlexMetadata] = []
        var start = 0
        while true {
            let container: PlexContainer<PlexMetadataList> = try await get(
                "/library/sections/\(section)/all",
                [("type", "\(type.rawValue)"), ("X-Plex-Container-Start", "\(start)"), ("X-Plex-Container-Size", "\(pageSize)")]
            )
            let page = container.mediaContainer.metadata
            all += page
            start += page.count
            let total = container.mediaContainer.totalSize ?? all.count
            if page.isEmpty || start >= total { break }
        }
        return all
    }

    /// Every track of an artist.
    func allLeaves(_ id: String) async throws -> [PlexMetadata] {
        let container: PlexContainer<PlexMetadataList> = try await get("/library/metadata/\(id)/allLeaves")
        return container.mediaContainer.metadata
    }

    func search(_ query: String, section: String?) async throws -> [PlexHub] {
        var parameters = [("query", query), ("limit", "20")]
        if let section { parameters.append(("sectionId", section)) }
        let container: PlexContainer<PlexHubList> = try await get("/hubs/search", parameters)
        return container.mediaContainer.hubs
    }

    // MARK: Ratings

    /// Rating is 0...10 (10 = five stars / loved). Pass nil to clear it.
    func rate(_ id: String, rating: Double?) async throws {
        try await send("PUT", "/:/rate", [
            ("key", id), ("identifier", libraryIdentifier), ("rating", rating.map { String(Int($0)) } ?? "-1"),
        ])
    }

    // MARK: Playlists

    func audioPlaylists() async throws -> [PlexMetadata] {
        let container: PlexContainer<PlexMetadataList> = try await get("/playlists", [("playlistType", "audio")])
        return container.mediaContainer.metadata
    }

    func playlistItems(_ id: String) async throws -> [PlexMetadata] {
        let container: PlexContainer<PlexMetadataList> = try await get("/playlists/\(id)/items")
        return container.mediaContainer.metadata
    }

    @discardableResult
    func createPlaylist(title: String, trackIDs: [String]) async throws -> PlexMetadata? {
        let request = PlexHTTP.request(
            url("/playlists", [("type", "audio"), ("title", title), ("smart", "0"), ("uri", trackURI(trackIDs))]),
            method: "POST", token: token, timeout: 60
        )
        let container = try await PlexHTTP.decode(PlexContainer<PlexMetadataList>.self, request)
        return container.mediaContainer.metadata.first
    }

    func addToPlaylist(_ id: String, trackIDs: [String]) async throws {
        try await send("PUT", "/playlists/\(id)/items", [("uri", trackURI(trackIDs))])
    }

    func removeFromPlaylist(_ id: String, itemID: String) async throws {
        try await send("DELETE", "/playlists/\(id)/items/\(itemID)")
    }

    func deletePlaylist(_ id: String) async throws {
        try await send("DELETE", "/playlists/\(id)")
    }

    // MARK: Lyrics

    func lyricsText(streamKey: String) async throws -> String? {
        let data = try await PlexHTTP.send(PlexHTTP.request(url(streamKey), token: token))
        return String(data: data, encoding: .utf8)
    }
}
