import Foundation
import Observation

/// Your Plex music library: artists, albums, songs and playlists.
@MainActor @Observable
final class MusicLibrary {
    private(set) var sectionID: String?
    private(set) var sectionTitle: String?
    private(set) var sections: [PlexDirectory] = []
    private(set) var artists: [PlexMetadata] = []
    private(set) var albums: [PlexMetadata] = []
    private(set) var tracks: [PlexMetadata] = []
    private(set) var playlists: [PlexMetadata] = []
    private(set) var isLoading = false
    private(set) var isLoadingTracks = false
    private(set) var tracksLoaded = false
    /// Local overrides while a rating change is being saved to Plex.
    private(set) var ratings: [String: Double] = [:]
    var errorMessage: String?

    @ObservationIgnored var server: PlexServer?
    @ObservationIgnored private var loadedSection: String?
    @ObservationIgnored private let defaults = UserDefaults.standard

    init() {
        sectionID = defaults.string(forKey: "music.libraryID")
        sectionTitle = defaults.string(forKey: "music.libraryTitle")
    }

    // MARK: Library selection

    func loadSections() async {
        guard let server else { return }
        do {
            sections = try await server.sections().filter { $0.type == "artist" }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func select(_ section: PlexDirectory) async {
        sectionID = section.key
        sectionTitle = section.title
        defaults.set(section.key, forKey: "music.libraryID")
        defaults.set(section.title, forKey: "music.libraryTitle")
        reset()
        await loadIfNeeded()
    }

    private func reset() {
        artists = []
        albums = []
        tracks = []
        playlists = []
        tracksLoaded = false
        loadedSection = nil
    }

    // MARK: Loading

    var isOnline: Bool { NetworkMonitor.shared.isOnline }

    /// Shows the saved copy of the music library right away, with no network needed.
    func loadCached() async {
        guard let server, let sectionID, albums.isEmpty else { return }
        async let cachedAlbumList = server.cachedItemsAsync("\(sectionID)-type\(PlexServer.MetadataType.album.rawValue)")
        async let cachedArtistList = server.cachedItemsAsync("\(sectionID)-type\(PlexServer.MetadataType.artist.rawValue)")
        async let cachedTrackList = server.cachedItemsAsync("\(sectionID)-type\(PlexServer.MetadataType.track.rawValue)")
        let (cachedAlbumsResult, cachedArtistsResult, cachedTracksResult) = await (cachedAlbumList, cachedArtistList, cachedTrackList)
        guard albums.isEmpty else { return }
        if let cachedAlbums = cachedAlbumsResult, let cachedArtists = cachedArtistsResult {
            albums = cachedAlbums.sorted { sortKey($0).localizedStandardCompare(sortKey($1)) == .orderedAscending }
            artists = cachedArtists.sorted { sortKey($0).localizedStandardCompare(sortKey($1)) == .orderedAscending }
        }
        if let cachedTracks = cachedTracksResult {
            tracks = cachedTracks.sorted { sortKey($0).localizedStandardCompare(sortKey($1)) == .orderedAscending }
            tracksLoaded = true
        }
        if let cachedPlaylists = server.cachedItems("playlists") {
            playlists = cachedPlaylists.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    func loadIfNeeded() async {
        guard let sectionID, loadedSection != sectionID else { return }
        await loadCached()
        await refresh()
    }

    /// Songs of an album from the saved song list, used when the album page itself was never saved.
    func tracks(inAlbum id: String) -> [PlexMetadata] {
        tracks.filter { $0.parentRatingKey == id }
    }

    func refresh() async {
        guard let server, let sectionID else { return }
        await loadCached()
        guard isOnline else { loadedSection = sectionID; return }
        isLoading = true
        defer { isLoading = false }
        do {
            async let albumRequest = server.cachedLibraryItems(section: sectionID, type: .album)
            async let artistRequest = server.cachedLibraryItems(section: sectionID, type: .artist)
            let (newAlbums, newArtists) = try await (albumRequest, artistRequest)
            albums = newAlbums.sorted { sortKey($0).localizedStandardCompare(sortKey($1)) == .orderedAscending }
            artists = newArtists.sorted { sortKey($0).localizedStandardCompare(sortKey($1)) == .orderedAscending }
            loadedSection = sectionID
        } catch {
            if albums.isEmpty { errorMessage = error.localizedDescription }
        }
        await loadPlaylists()
        prefetchCovers()
        // Keep the song list saved too, so every album can be opened offline.
        // The full song list is big; re-fetch it at most once a day (it is already saved on disk).
        let last = defaults.object(forKey: "music.tracksFetchedAt") as? Date ?? .distantPast
        if Date().timeIntervalSince(last) > 86_400 || tracks.isEmpty {
            tracksLoaded = false
            Task {
                await loadTracks()
                if tracksLoaded { defaults.set(Date(), forKey: "music.tracksFetchedAt") }
            }
        }
    }

    func prefetchCovers() {
        guard let server else { return }
        let urls = albums.compactMap { server.imageURL($0.thumb, size: 1024) }
            + artists.compactMap { server.imageURL($0.thumb, size: 512) }
            + playlists.compactMap { server.imageURL($0.composite, size: 1024) }
        Task.detached(priority: .utility) { await ImagePipeline.shared.prefetch(urls) }
    }

    private func sortKey(_ item: PlexMetadata) -> String {
        item.titleSort?.nonEmpty ?? item.title
    }

    func loadTracks() async {
        guard let server, let sectionID, !tracksLoaded, !isLoadingTracks else { return }
        isLoadingTracks = true
        defer { isLoadingTracks = false }
        do {
            let all = try await server.cachedLibraryItems(section: sectionID, type: .track)
            tracks = all.sorted { sortKey($0).localizedStandardCompare(sortKey($1)) == .orderedAscending }
            tracksLoaded = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadPlaylists() async {
        guard let server else { return }
        if let list = try? await server.cachedPlaylists() {
            playlists = list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    // MARK: Lookups

    func album(_ id: String) -> PlexMetadata? { albums.first { $0.ratingKey == id } }
    func artist(_ id: String) -> PlexMetadata? { artists.first { $0.ratingKey == id } }
    func playlist(_ id: String) -> PlexMetadata? { playlists.first { $0.ratingKey == id } }

    func albums(by artistID: String) -> [PlexMetadata] {
        albums.filter { $0.parentRatingKey == artistID }
            .sorted { ($0.year ?? 0, $0.title) > ($1.year ?? 0, $1.title) }
    }

    var recentlyAdded: [PlexMetadata] {
        Array(albums.sorted { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) }.prefix(20))
    }

    var recentlyPlayed: [PlexMetadata] {
        Array(albums.filter { ($0.lastViewedAt ?? 0) > 0 }.sorted { ($0.lastViewedAt ?? 0) > ($1.lastViewedAt ?? 0) }.prefix(20))
    }

    var favouriteAlbums: [PlexMetadata] {
        albums.filter { isFavourite($0.ratingKey, base: $0.userRating) }
    }

    var favouriteTracks: [PlexMetadata] {
        tracks.filter { isFavourite($0.ratingKey, base: $0.userRating) }
    }

    func playlistKey(_ id: String) -> String { "music:playlist:\(id)" }
    func albumKey(_ id: String) -> String { "music:album:\(id)" }

    // MARK: Ratings

    func isFavourite(_ id: String, base: Double?) -> Bool {
        (ratings[id] ?? base ?? 0) >= 9
    }

    func setFavourite(_ id: String, _ favourite: Bool) async {
        ratings[id] = favourite ? 10 : 0
        guard let server else { return }
        do {
            try await server.rate(id, rating: favourite ? 10 : nil)
        } catch {
            ratings[id] = nil
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Playlists

    func createPlaylist(title: String, tracks ids: [String]) async {
        guard let server else { return }
        do {
            try await server.createPlaylist(title: title, trackIDs: ids)
            await loadPlaylists()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func add(_ ids: [String], toPlaylist id: String) async {
        guard let server else { return }
        do {
            try await server.addToPlaylist(id, trackIDs: ids)
            await loadPlaylists()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func remove(itemID: String, fromPlaylist id: String) async {
        guard let server else { return }
        do {
            try await server.removeFromPlaylist(id, itemID: itemID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deletePlaylist(_ id: String) async {
        guard let server else { return }
        do {
            try await server.deletePlaylist(id)
            playlists.removeAll { $0.ratingKey == id }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
