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

/// The saved library IDs (newer versions store a list; older ones stored one).
func storedLibraryIDs(_ defaults: UserDefaults, idsKey: String, legacyKey: String) -> [String] {
    if let ids = defaults.stringArray(forKey: idsKey), !ids.isEmpty { return ids }
    if let legacy = defaults.string(forKey: legacyKey) { return [legacy] }
    return []
}

// MARK: - Offline cache

extension PlexServer {
    /// Albums and artists of several libraries at once, combined.
    func albumsAndArtists(sections ids: [String]) async throws -> (albums: [PlexMetadata], artists: [PlexMetadata]) {
        try await withThrowingTaskGroup(of: (Int, [PlexMetadata], [PlexMetadata]).self) { group in
            for (position, id) in ids.enumerated() {
                group.addTask {
                    async let albums = self.cachedLibraryItems(section: id, type: .album)
                    async let artists = self.cachedLibraryItems(section: id, type: .artist)
                    return try await (position, albums, artists)
                }
            }
            var parts: [(Int, [PlexMetadata], [PlexMetadata])] = []
            for try await part in group { parts.append(part) }
            parts.sort { $0.0 < $1.0 }
            return (Self.unique(parts.flatMap { $0.1 }), Self.unique(parts.flatMap { $0.2 }))
        }
    }

    func albums(sections ids: [String]) async throws -> [PlexMetadata] {
        var all: [PlexMetadata] = []
        for id in ids { all += try await cachedLibraryItems(section: id, type: .album) }
        return Self.unique(all)
    }

    func artists(sections ids: [String]) async throws -> [PlexMetadata] {
        var all: [PlexMetadata] = []
        for id in ids { all += try await cachedLibraryItems(section: id, type: .artist) }
        return Self.unique(all)
    }

    /// Every song of several libraries, combined.
    func tracks(sections ids: [String]) async throws -> [PlexMetadata] {
        var all: [PlexMetadata] = []
        for id in ids { all += try await cachedLibraryItems(section: id, type: .track) }
        return Self.unique(all)
    }

    static func unique(_ items: [PlexMetadata]) -> [PlexMetadata] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.ratingKey).inserted }
    }

    private func cacheName(_ suffix: String) -> String { "\(machineIdentifier)-\(suffix)" }

    /// Paged fetch that also returns the raw responses, so they can be saved for offline browsing.
    func allItemsRaw(section: String, type: MetadataType, pageSize: Int = 1000) async throws -> (items: [PlexMetadata], pages: [Data]) {
        var all: [PlexMetadata] = []
        var pages: [Data] = []
        var start = 0
        while true {
            let data = try await rawGet(
                "/library/sections/\(section)/all",
                [("type", "\(type.rawValue)"), ("X-Plex-Container-Start", "\(start)"), ("X-Plex-Container-Size", "\(pageSize)")]
            )
            let container = try JSONDecoder().decode(PlexContainer<PlexMetadataList>.self, from: data)
            let page = container.mediaContainer.metadata
            pages.append(data)
            all += page
            start += page.count
            let total = container.mediaContainer.totalSize ?? all.count
            if page.isEmpty || start >= total { break }
        }
        return (all, pages)
    }

    /// Library list that is saved to disk when fetched, and read from disk when offline or unreachable.
    func cachedLibraryItems(section: String, type: MetadataType, preferCache: Bool = false) async throws -> [PlexMetadata] {
        let name = cacheName("\(section)-type\(type.rawValue)")
        if preferCache || !NetworkMonitor.isOnlineNow, let cached = LibraryDiskCache.load(name: name) { return cached }
        do {
            let result = try await allItemsRaw(section: section, type: type)
            LibraryDiskCache.save(result.pages, name: name)
            return result.items
        } catch {
            if let cached = LibraryDiskCache.load(name: name) { return cached }
            throw error
        }
    }

    func cachedItemsAsync(_ suffix: String) async -> [PlexMetadata]? {
        await LibraryDiskCache.loadAsync(name: cacheName(suffix))
    }

    func hasCached(_ suffix: String) -> Bool {
        LibraryDiskCache.exists(name: cacheName(suffix))
    }

    func cachedItems(_ suffix: String) -> [PlexMetadata]? {
        LibraryDiskCache.load(name: cacheName(suffix))
    }

    /// Fetches `path`, saves the response under `suffix`, and falls back to the saved copy if that fails.
    func cachedList(_ path: String, _ query: [(String, String)] = [], suffix: String, preferCache: Bool = false) async throws -> [PlexMetadata] {
        let name = cacheName(suffix)
        if preferCache || !NetworkMonitor.isOnlineNow, let cached = LibraryDiskCache.load(name: name) { return cached }
        do {
            let data = try await rawGet(path, query)
            let container = try JSONDecoder().decode(PlexContainer<PlexMetadataList>.self, from: data)
            LibraryDiskCache.save([data], name: name)
            return container.mediaContainer.metadata
        } catch {
            if let cached = LibraryDiskCache.load(name: name) { return cached }
            throw error
        }
    }

    func cachedChildren(_ id: String, preferCache: Bool = false) async throws -> [PlexMetadata] {
        try await cachedList("/library/metadata/\(id)/children", suffix: "children-\(id)", preferCache: preferCache)
    }

    func cachedPlaylists(preferCache: Bool = false) async throws -> [PlexMetadata] {
        try await cachedList("/playlists", [("playlistType", "audio")], suffix: "playlists", preferCache: preferCache)
    }

    func cachedPlaylistItems(_ id: String, preferCache: Bool = false) async throws -> [PlexMetadata] {
        try await cachedList("/playlists/\(id)/items", suffix: "playlist-\(id)", preferCache: preferCache)
    }

    func cachedAllLeaves(_ id: String, preferCache: Bool = false) async throws -> [PlexMetadata] {
        try await cachedList("/library/metadata/\(id)/allLeaves", suffix: "leaves-\(id)", preferCache: preferCache)
    }

    /// A single item saved from a library list, for opening offline.
    func cachedLibraryName(section: String, type: MetadataType) -> String {
        cacheName("\(section)-type\(type.rawValue)")
    }

    // MARK: Download quality

    /// Server-converted MP3 of a track, for smaller downloads. Plex converts on the NAS, so it can be slow.
    func transcodeURL(trackID: String, kbps: Int) -> URL {
        url("/music/:/transcode/universal/start.mp3", [
            ("path", "/library/metadata/\(trackID)"),
            ("mediaIndex", "0"), ("partIndex", "0"),
            ("protocol", "http"), ("directPlay", "0"), ("directStream", "0"),
            ("audioCodec", "mp3"),
            ("maxAudioBitrate", "\(kbps)"), ("musicBitrate", "\(kbps)"),
        ])
    }
}
