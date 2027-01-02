import Foundation
import Observation

/// Your Plex music library: artists, albums, songs and playlists.
@MainActor @Observable
final class MusicLibrary {
    /// The music libraries combined in the app (one or more).
    private(set) var sectionIDs: [String] = []
    private(set) var sectionTitles: [String] = []
    var sectionID: String? { sectionIDs.first }
    var sectionTitle: String? { sectionTitles.isEmpty ? nil : sectionTitles.joined(separator: ", ") }
    private(set) var sections: [PlexDirectory] = []
    private(set) var artists: [PlexMetadata] = [] {
        didSet { artistIndex = Dictionary(artists.map { ($0.ratingKey, $0) }, uniquingKeysWith: { first, _ in first }) }
    }
    private(set) var albums: [PlexMetadata] = [] {
        didSet {
            albumIndex = Dictionary(albums.map { ($0.ratingKey, $0) }, uniquingKeysWith: { first, _ in first })
            addedCache = nil
            playedCache = nil
        }
    }
    private(set) var tracks: [PlexMetadata] = [] { didSet { favouriteTracksCache = nil } }
    // Lookups and lists that screens ask for on every redraw.
    @ObservationIgnored private var artistIndex: [String: PlexMetadata] = [:]
    @ObservationIgnored private var albumIndex: [String: PlexMetadata] = [:]
    @ObservationIgnored private var addedCache: [PlexMetadata]?
    @ObservationIgnored private var playedCache: [PlexMetadata]?
    @ObservationIgnored private var favouriteTracksCache: [PlexMetadata]?
    @ObservationIgnored private var cacheTask: Task<Void, Never>?
    @ObservationIgnored private var lastRefresh = Date.distantPast
    private(set) var playlists: [PlexMetadata] = []
    /// Plex's automatic playlists that share a name are shown as one: the id that stands for them, to all of theirs.
    private(set) var twins: [String: [String]] = [:]
    private var twinCounts: [String: Int] = [:]
    private(set) var isLoading = false
    private(set) var isLoadingTracks = false
    private(set) var tracksLoaded = false
    /// Local overrides while a rating change is being saved to Plex.
    private(set) var ratings: [String: Double] = [:] { didSet { favouriteTracksCache = nil } }
    /// Shown by the app as an alert.
    var errorMessage: String? { didSet { if let errorMessage { onError?(errorMessage) } } }
    @ObservationIgnored var onError: ((String) -> Void)?

    @ObservationIgnored var server: PlexServer?
    @ObservationIgnored private var loadedSection: String?
    @ObservationIgnored private let defaults = UserDefaults.standard

    init() {
        sectionIDs = storedLibraryIDs(defaults, idsKey: "music.libraryIDs", legacyKey: "music.libraryID")
        sectionTitles = defaults.stringArray(forKey: "music.libraryTitles")
            ?? defaults.string(forKey: "music.libraryTitle").map { [$0] } ?? []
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

    func select(_ chosen: [PlexDirectory]) async {
        guard !chosen.isEmpty else { return }
        sectionIDs = chosen.map(\.key)
        sectionTitles = chosen.map(\.title)
        defaults.set(sectionIDs, forKey: "music.libraryIDs")
        defaults.set(sectionTitles, forKey: "music.libraryTitles")
        defaults.removeObject(forKey: "music.libraryID")
        defaults.removeObject(forKey: "music.libraryTitle")
        reset()
        await loadIfNeeded()
    }

    private func reset() {
        artists = []
        albums = []
        tracks = []
        playlists = []
        twins = [:]
        twinCounts = [:]
        tracksLoaded = false
        loadedSection = nil
        lastRefresh = .distantPast
    }

    /// Forgets the chosen libraries and everything in them (signing out, or moving to another server).
    func clear() {
        sectionIDs = []
        sectionTitles = []
        sections = []
        ratings = [:]
        for key in ["music.libraryIDs", "music.libraryTitles", "music.libraryID", "music.libraryTitle",
                    "music.tracksFetchedAt", Self.verdictsKey] { defaults.removeObject(forKey: key) }
        reset()
    }

    /// Sorting tens of thousands of songs takes a moment, so it's done off the main thread.
    nonisolated private static func byTitle(_ items: [PlexMetadata]) async -> [PlexMetadata] {
        items.map { ($0.titleSort?.nonEmpty ?? $0.title, $0) }
            .sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
            .map { $0.1 }
    }

    // MARK: Loading

    var isOnline: Bool { NetworkMonitor.shared.isOnline }

    /// Shows the saved copy of the music library right away, with no network needed.
    func loadCached() async {
        while let running = cacheTask { await running.value }       // never read and decode the same files twice at once
        guard server != nil, !sectionIDs.isEmpty, albums.isEmpty else { return }
        let task = Task {
            await readCache()
            cacheTask = nil
        }
        cacheTask = task
        await task.value
    }

    private func readCache() async {
        guard let server else { return }
        let ids = sectionIDs
        var cachedAlbumsResult: [PlexMetadata]?
        var cachedArtistsResult: [PlexMetadata]?
        var cachedTracksResult: [PlexMetadata]?
        for id in ids {
            async let cachedAlbumList = server.cachedItemsAsync("\(id)-type\(PlexServer.MetadataType.album.rawValue)")
            async let cachedArtistList = server.cachedItemsAsync("\(id)-type\(PlexServer.MetadataType.artist.rawValue)")
            async let cachedTrackList = server.cachedItemsAsync("\(id)-type\(PlexServer.MetadataType.track.rawValue)")
            let (a, b, c) = await (cachedAlbumList, cachedArtistList, cachedTrackList)
            if let a, let b {
                cachedAlbumsResult = (cachedAlbumsResult ?? []) + a
                cachedArtistsResult = (cachedArtistsResult ?? []) + b
            }
            if let c { cachedTracksResult = (cachedTracksResult ?? []) + c }
        }
        cachedAlbumsResult = cachedAlbumsResult.map(PlexServer.unique)
        cachedArtistsResult = cachedArtistsResult.map(PlexServer.unique)
        cachedTracksResult = cachedTracksResult.map(PlexServer.unique)
        if let cachedAlbums = cachedAlbumsResult, let cachedArtists = cachedArtistsResult {
            let sortedAlbums = await Self.byTitle(cachedAlbums)
            let sortedArtists = await Self.byTitle(cachedArtists)
            guard albums.isEmpty, ids == sectionIDs else { return }
            albums = sortedAlbums
            artists = sortedArtists
        }
        if let cachedTracks = cachedTracksResult {
            let sortedTracks = await Self.byTitle(cachedTracks)
            guard ids == sectionIDs else { return }
            if tracks.isEmpty { tracks = sortedTracks }
            tracksLoaded = true
        }
        guard ids == sectionIDs, playlists.isEmpty else { return }
        if let cachedPlaylists = server.cachedItems("playlists") {
            // Only playlists already known to be music; the rest are sorted out by loadPlaylists().
            let known = savedPlaylistVerdicts
            playlists = combined(cachedPlaylists.filter { known[playlistStamp($0, server: server)] == true })
        }
    }

    func loadIfNeeded() async {
        guard !sectionIDs.isEmpty, loadedSection != sectionIDs.joined(separator: ",") else { return }
        await loadCached()
        await refresh()
    }

    /// Songs of an album from the saved song list, used when the album page itself was never saved.
    func tracks(inAlbum id: String) -> [PlexMetadata] {
        tracks.filter { $0.parentRatingKey == id }
    }

    /// With `force` off (the app was reopened) nothing happens if the library was refreshed in the last two minutes.
    func refresh(force: Bool = true) async {
        guard let server, !sectionIDs.isEmpty else { return }
        if !force, Date().timeIntervalSince(lastRefresh) < 120 { return }
        let ids = sectionIDs
        let sectionKey = sectionIDs.joined(separator: ",")
        await loadCached()
        guard isOnline else { loadedSection = sectionKey; return }
        isLoading = true
        lastRefresh = Date()
        defer { isLoading = false }
        do {
            let (newAlbums, newArtists) = try await server.albumsAndArtists(sections: ids)
            let sortedAlbums = await Self.byTitle(newAlbums)
            let sortedArtists = await Self.byTitle(newArtists)
            guard ids == sectionIDs else { return }     // other libraries were chosen meanwhile
            if sortedAlbums != albums { albums = sortedAlbums }
            if sortedArtists != artists { artists = sortedArtists }
            loadedSection = sectionKey
        } catch {
            guard ids == sectionIDs else { return }
            lastRefresh = .distantPast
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

    func loadTracks() async {
        guard let server, !sectionIDs.isEmpty, !tracksLoaded, !isLoadingTracks else { return }
        let ids = sectionIDs
        isLoadingTracks = true
        do {
            let fetched = try await server.tracks(sections: ids)
            let all = await Self.byTitle(fetched)
            if ids == sectionIDs {
                if all != tracks { tracks = all }
                tracksLoaded = true
            }
        } catch {
            if tracks.isEmpty { errorMessage = error.localizedDescription }
        }
        isLoadingTracks = false
        // Other libraries were chosen while this was loading: fetch their songs instead.
        if ids != sectionIDs { await loadTracks() }
    }

    func loadPlaylists() async {
        guard let server, let list = try? await server.cachedPlaylists() else { return }
        let sections = sectionIDs
        let known = savedPlaylistVerdicts
        var verdicts: [String: Bool] = [:]
        var music: [PlexMetadata] = []
        for playlist in list {
            let stamp = playlistStamp(playlist, server: server)
            if let verdict = known[stamp] {
                verdicts[stamp] = verdict
                if verdict { music.append(playlist) }
            } else if let items = try? await server.cachedPlaylistItems(playlist.ratingKey) {
                // An empty automatic playlist (Plex makes "❤️ Tracks" by itself) stays out until it has songs.
                let waiting = items.isEmpty && playlist.smart == true
                let verdict = !waiting && isMusic(items)
                if !albums.isEmpty, !waiting { verdicts[stamp] = verdict }
                if verdict { music.append(playlist) }
            }
        }
        // The library was changed while this was loading: a newer load takes over.
        guard sections == sectionIDs else { return }
        defaults.set(verdicts, forKey: Self.verdictsKey)
        playlists = combined(music)
    }

    /// Sorted by name, with automatic playlists of the same name (Plex can have "❤️ Tracks" twice) made one.
    private func combined(_ list: [PlexMetadata]) -> [PlexMetadata] {
        var same: [String: [PlexMetadata]] = [:]
        for playlist in list where playlist.smart == true { same[playlist.title, default: []].append(playlist) }
        var ids: [String: [String]] = [:]
        var counts: [String: Int] = [:]
        var hidden = Set<String>()
        for group in same.values where group.count > 1 {
            // The oldest stands for them, so a download of it keeps its name from one start to the next.
            let ordered = group.map(\.ratingKey).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            ids[ordered[0]] = ordered
            counts[ordered[0]] = group.reduce(0) { $0 + ($1.leafCount ?? 0) }
            hidden.formUnion(ordered.dropFirst())
        }
        twins = ids
        twinCounts = counts
        return list.filter { !hidden.contains($0.ratingKey) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func songCount(_ playlist: PlexMetadata) -> Int { twinCounts[playlist.ratingKey] ?? playlist.leafCount ?? 0 }

    /// A playlist's songs; for a combined one, those of each, every song once.
    func items(ofPlaylist id: String, preferCache: Bool = false) async throws -> [PlexMetadata] {
        guard let server else { return [] }
        guard let all = twins[id] else { return try await server.cachedPlaylistItems(id, preferCache: preferCache) }
        var seen = Set<String>()
        var result: [PlexMetadata] = []
        for one in all {
            let items = try await server.cachedPlaylistItems(one, preferCache: preferCache)
            result += items.filter { seen.insert($0.ratingKey).inserted }
        }
        return result
    }

    // MARK: Music or audiobook playlist

    // Plex keeps one playlist list for the whole server, so audiobook playlists have to be left out here.

    private static let verdictsKey = "music.playlistVerdicts2"

    private var savedPlaylistVerdicts: [String: Bool] {
        defaults.dictionary(forKey: Self.verdictsKey) as? [String: Bool] ?? [:]
    }

    private var audiobookSectionIDs: Set<String> {
        Set(storedLibraryIDs(defaults, idsKey: "plex.libraryIDs", legacyKey: "plex.libraryID")).subtracting(sectionIDs)
    }

    /// Changes whenever the playlist or the chosen libraries change, so each playlist is only inspected once.
    private func playlistStamp(_ playlist: PlexMetadata, server: PlexServer) -> String {
        [server.machineIdentifier, playlist.ratingKey, "\(playlist.updatedAt ?? 0)", "\(playlist.leafCount ?? 0)",
         sectionIDs.joined(separator: ","), audiobookSectionIDs.sorted().joined(separator: ",")].joined(separator: "|")
    }

    /// True when the playlist has songs from the chosen music libraries and nothing from the audiobook libraries.
    private func isMusic(_ items: [PlexMetadata]) -> Bool {
        if items.isEmpty { return true }
        let books = audiobookSectionIDs
        if items.contains(where: { $0.librarySectionID.map(books.contains) ?? false }) { return false }
        let albumIDs = Set(albums.map(\.ratingKey))
        return items.contains { item in
            if let section = item.librarySectionID { return sectionIDs.contains(section) }
            return item.parentRatingKey.map(albumIDs.contains) ?? false
        }
    }

    // MARK: Lookups

    func album(_ id: String) -> PlexMetadata? { _ = albums; return albumIndex[id] }
    func artist(_ id: String) -> PlexMetadata? { _ = artists; return artistIndex[id] }
    func playlist(_ id: String) -> PlexMetadata? { playlists.first { $0.ratingKey == id } }

    func albums(by artistID: String) -> [PlexMetadata] {
        albums.filter { $0.parentRatingKey == artistID }
            .sorted { ($0.year ?? 0, $0.title) > ($1.year ?? 0, $1.title) }
    }

    var recentlyAdded: [PlexMetadata] {
        let list = albums
        if let addedCache { return addedCache }
        let built = Array(list.sorted { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) }.prefix(20))
        addedCache = built
        return built
    }

    var recentlyPlayed: [PlexMetadata] {
        let list = albums
        if let playedCache { return playedCache }
        let built = Array(list.filter { ($0.lastViewedAt ?? 0) > 0 }.sorted { ($0.lastViewedAt ?? 0) > ($1.lastViewedAt ?? 0) }.prefix(20))
        playedCache = built
        return built
    }

    var favouriteAlbums: [PlexMetadata] {
        albums.filter { isFavourite($0.ratingKey, base: $0.userRating) }
    }

    var favouriteTracks: [PlexMetadata] {
        let list = tracks
        _ = ratings
        if let favouriteTracksCache { return favouriteTracksCache }
        let built = list.filter { isFavourite($0.ratingKey, base: $0.userRating) }
        favouriteTracksCache = built
        return built
    }

    func playlistKey(_ id: String) -> String { "music:playlist:\(id)" }
    func albumKey(_ id: String) -> String { "music:album:\(id)" }
    /// A song downloaded on its own.
    func songKey(_ id: String) -> String { "music:song:\(id)" }

    // MARK: Ratings

    func isFavourite(_ id: String, base: Double?) -> Bool {
        (ratings[id] ?? base ?? 0) >= 9
    }

    func setFavourite(_ id: String, _ favourite: Bool) async {
        let before = ratings[id]
        ratings[id] = favourite ? 10 : 0
        guard let server else { return }
        do {
            try await server.rate(id, rating: favourite ? 10 : nil)
        } catch {
            ratings[id] = before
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

    func renamePlaylist(_ id: String, title: String) async {
        guard let server else { return }
        do {
            try await server.renamePlaylist(id, title: title)
            await loadPlaylists()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// False when Plex didn't take the new order.
    func move(itemID: String, after: String?, inPlaylist id: String) async -> Bool {
        guard let server else { return false }
        do {
            try await server.movePlaylistItem(id, itemID: itemID, after: after)
            // The saved copy for offline use gets the new order too.
            _ = try? await server.cachedPlaylistItems(id)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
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
