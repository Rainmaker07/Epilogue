import Foundation
import Observation

/// A set of audiobooks: a series, an author, or a Plex playlist.
struct TVGroup: Identifiable, Hashable {
    let name: String
    let books: [PlexMetadata]
    var isPlaylist = false
    var id: String { (isPlaylist ? "p:" : "s:") + name }
}

/// Sign-in, server and library state for the Apple TV app. It only streams: nothing is downloaded.
@MainActor @Observable
final class TVModel {
    enum Phase { case launching, signedOut, choosingServer, choosingLibraries, ready }

    var phase: Phase = .launching
    var pinCode: String?
    var errorMessage: String?
    private(set) var servers: [PlexResource] = []
    private(set) var sections: [PlexDirectory] = []
    private(set) var server: PlexServer?
    /// The chosen libraries; several are combined into one.
    private(set) var bookSectionIDs: [String] = []
    private(set) var musicSectionIDs: [String] = []
    var bookSectionID: String? { bookSectionIDs.first }
    var musicSectionID: String? { musicSectionIDs.first }
    private(set) var books: [PlexMetadata] = [] {
        didSet { seriesCache = nil; authorsCache = nil }
    }
    @ObservationIgnored private var seriesCache: [TVGroup]?
    @ObservationIgnored private var authorsCache: [TVGroup]?
    private(set) var musicAlbums: [PlexMetadata] = []
    private(set) var isLoading = false
    private(set) var musicArtists: [PlexMetadata] = []
    private(set) var songs: [PlexMetadata] = []
    private(set) var bookPlaylists: [TVGroup] = []
    private(set) var musicPlaylists: [PlexMetadata] = []
    private(set) var fractions: [String: Double] = [:]
    private(set) var readingList: [String] = UserDefaults.standard.stringArray(forKey: "tv.readingList") ?? []
    private(set) var finishedOverrides: [String: Bool] = [:]
    var tab = 0

    @ObservationIgnored private var accountToken: String?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private let defaults = UserDefaults.standard

    // MARK: Launch

    func bootstrap() async {
        accountToken = Keychain.get("tv.accountToken")
        guard accountToken != nil else { await beginSignIn(); return }
        guard let saved = savedServer() else {
            phase = .choosingServer
            await loadServers()
            return
        }
        server = saved
        bookSectionIDs = storedLibraryIDs(defaults, idsKey: "tv.bookSections", legacyKey: "tv.bookSection")
        musicSectionIDs = storedLibraryIDs(defaults, idsKey: "tv.musicSections", legacyKey: "tv.musicSection")
        if bookSectionIDs.isEmpty && musicSectionIDs.isEmpty {
            phase = .choosingLibraries
            await loadSections()
        } else {
            phase = .ready
            await refresh()
        }
    }

    // MARK: Sign in (type a short code at plex.tv/link)

    func beginSignIn() async {
        pollTask?.cancel()
        phase = .signedOut
        pinCode = nil
        errorMessage = nil
        do {
            let pin = try await PlexTV.createPin(strong: false)
            pinCode = pin.code
            pollTask = Task { [weak self] in
                // The code stays valid for about 15 minutes.
                for _ in 0..<400 {
                    try? await Task.sleep(for: .seconds(2))
                    if Task.isCancelled { return }
                    if let checked = try? await PlexTV.checkPin(id: pin.id), let token = checked.authToken {
                        await self?.signedIn(token: token)
                        return
                    }
                }
                await self?.beginSignIn()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func signedIn(token: String) async {
        Keychain.set(token, for: "tv.accountToken")
        accountToken = token
        phase = .choosingServer
        await loadServers()
    }

    func signOut() {
        pollTask?.cancel()
        Keychain.set(nil, for: "tv.accountToken")
        Keychain.set(nil, for: "tv.serverToken")
        for key in ["tv.server", "tv.bookSection", "tv.musicSection"] { defaults.removeObject(forKey: key) }
        LibraryDiskCache.clear()
        accountToken = nil
        server = nil
        books = []
        musicAlbums = []
        Task { await beginSignIn() }
    }

    // MARK: Server and libraries

    func loadServers() async {
        guard let accountToken else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            servers = try await PlexTV.servers(token: accountToken)
            if servers.count == 1, let only = servers.first { await choose(only) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func changeServer() {
        phase = .choosingServer
        Task { await loadServers() }
    }

    func choose(_ resource: PlexResource) async {
        guard let accountToken else { return }
        isLoading = true
        defer { isLoading = false }
        guard let url = await PlexTV.bestConnection(for: resource, fallbackToken: accountToken) else {
            errorMessage = PlexError.noReachableConnection.localizedDescription
            return
        }
        let token = resource.accessToken ?? accountToken
        let chosen = PlexServer(name: resource.name, machineIdentifier: resource.clientIdentifier, baseURL: url, token: token)
        save(chosen)
        server = chosen
        errorMessage = nil
        phase = .choosingLibraries
        await loadSections()
    }

    func loadSections() async {
        guard let server else { return }
        do {
            sections = try await server.sections().filter { $0.type == "artist" }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func changeLibraries() {
        phase = .choosingLibraries
        Task { await loadSections() }
    }

    func chooseLibraries(books bookIDs: [String], music musicIDs: [String]) {
        bookSectionIDs = bookIDs
        musicSectionIDs = musicIDs
        defaults.set(bookIDs, forKey: "tv.bookSections")
        defaults.set(musicIDs, forKey: "tv.musicSections")
        defaults.removeObject(forKey: "tv.bookSection")
        defaults.removeObject(forKey: "tv.musicSection")
        books = []
        musicAlbums = []
        musicArtists = []
        songs = []
        phase = .ready
        Task { await refresh() }
    }

    private func save(_ server: PlexServer) {
        var stored = server
        stored.token = ""
        defaults.set(try? JSONEncoder().encode(stored), forKey: "tv.server")
        Keychain.set(server.token, for: "tv.serverToken")
    }

    private func savedServer() -> PlexServer? {
        guard let data = defaults.data(forKey: "tv.server"),
              var stored = try? JSONDecoder().decode(PlexServer.self, from: data),
              let token = Keychain.get("tv.serverToken") else { return nil }
        stored.token = token
        return stored
    }

    // MARK: Library

    func refresh() async {
        guard server != nil else { return }
        isLoading = true
        defer { isLoading = false }
        if await load() { return }
        // The server may have moved to another address: look it up again and retry once.
        if await reconnect() { _ = await load() }
    }

    private func load() async -> Bool {
        guard let server else { return false }
        var ok = true
        if !bookSectionIDs.isEmpty {
            if let items = try? await server.albums(sections: bookSectionIDs) {
                books = items.sorted { ($0.titleSort ?? $0.title).localizedStandardCompare($1.titleSort ?? $1.title) == .orderedAscending }
            } else { ok = false }
        }
        if !musicSectionIDs.isEmpty {
            if let items = try? await server.albums(sections: musicSectionIDs) {
                musicAlbums = items.sorted { ($0.titleSort ?? $0.title).localizedStandardCompare($1.titleSort ?? $1.title) == .orderedAscending }
            } else { ok = false }
        }
        if !musicSectionIDs.isEmpty, let artists = try? await server.artists(sections: musicSectionIDs) {
            musicArtists = artists.sorted { ($0.titleSort ?? $0.title).localizedStandardCompare($1.titleSort ?? $1.title) == .orderedAscending }
        }
        Task { await loadProgress() }
        if !ok && books.isEmpty && musicAlbums.isEmpty { errorMessage = PlexError.noReachableConnection.localizedDescription }
        return ok
    }

    private func reconnect() async -> Bool {
        guard let current = server, let accountToken,
              let resources = try? await PlexTV.servers(token: accountToken),
              let resource = resources.first(where: { $0.clientIdentifier == current.machineIdentifier }),
              let url = await PlexTV.bestConnection(for: resource, fallbackToken: accountToken) else { return false }
        var updated = current
        updated.baseURL = url
        server = updated
        save(updated)
        return true
    }

    /// Audiobooks that have been started but not finished, most recent first.
    var continueListening: [PlexMetadata] {
        books.filter { ($0.lastViewedAt ?? 0) > 0 && ($0.viewedLeafCount ?? 0) < ($0.leafCount ?? 1) }
            .sorted { ($0.lastViewedAt ?? 0) > ($1.lastViewedAt ?? 0) }
    }

    func imageURL(_ path: String?, size: Int = 400) -> URL? { server?.imageURL(path, size: size) }

    // MARK: Groups (series, authors, playlists)

    var series: [TVGroup] {
        _ = books
        if let seriesCache { return seriesCache }
        var map: [String: [PlexMetadata]] = [:]
        for book in books { if let name = book.collections.first?.tag, !name.isEmpty { map[name, default: []].append(book) } }
        let built = map.map { TVGroup(name: $0.key, books: $0.value.sorted { ($0.year ?? .max, $0.title) < ($1.year ?? .max, $1.title) }) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        seriesCache = built
        return built
    }

    var authors: [TVGroup] {
        _ = books
        if let authorsCache { return authorsCache }
        var map: [String: [PlexMetadata]] = [:]
        for book in books { map[book.parentTitle ?? "Unknown Author", default: []].append(book) }
        let built = map.map { TVGroup(name: $0.key, books: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        authorsCache = built
        return built
    }

    /// Audio playlists: those made of audiobooks become book playlists, the rest are music playlists.
    func loadPlaylists() async {
        guard let server else { return }
        let lists = (try? await server.cachedPlaylists()) ?? []
        let ids = Set(books.map(\.ratingKey))
        var groups: [TVGroup] = []
        var music: [PlexMetadata] = []
        for list in lists {
            let items = (try? await server.cachedPlaylistItems(list.ratingKey)) ?? []
            var seen = Set<String>()
            var ordered: [PlexMetadata] = []
            var matched = 0
            for item in items {
                guard let id = item.parentRatingKey, ids.contains(id), let book = books.first(where: { $0.ratingKey == id }) else { continue }
                matched += 1
                if seen.insert(id).inserted { ordered.append(book) }
            }
            if !ordered.isEmpty, matched * 2 >= items.count {
                groups.append(TVGroup(name: list.title, books: ordered, isPlaylist: true))
            } else {
                music.append(list)
            }
        }
        bookPlaylists = groups.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        musicPlaylists = music.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func loadSongs() async {
        guard songs.isEmpty, let server, !musicSectionIDs.isEmpty else { return }
        if let all = try? await server.tracks(sections: musicSectionIDs) {
            songs = all.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    // MARK: Progress, finished, reading list

    func isFinished(_ book: PlexMetadata) -> Bool {
        if let override = finishedOverrides[book.ratingKey] { return override }
        let total = book.leafCount ?? 0
        return total > 0 && (book.viewedLeafCount ?? 0) >= total
    }

    /// 0...1 for a started, unfinished book; nil when untouched or finished.
    func progress(for book: PlexMetadata) -> Double? {
        if isFinished(book) { return nil }
        if let value = fractions[book.ratingKey], value > 0.005 { return min(value, 0.995) }
        let total = book.leafCount ?? 0
        if total > 1, let viewed = book.viewedLeafCount, viewed > 0 { return Double(viewed) / Double(total) }
        return nil
    }

    /// Plex's listening position for started single-file books (Plex only reports it on the file).
    func loadProgress() async {
        guard let server else { return }
        let started = continueListening.prefix(24).filter { ($0.leafCount ?? 1) <= 1 }
        await withTaskGroup(of: (String, Double)?.self) { group in
            for book in started {
                group.addTask {
                    guard let tracks = try? await server.children(book.ratingKey), let track = tracks.first,
                          let offset = track.viewOffset, track.seconds > 0 else { return nil }
                    return (book.ratingKey, min(1, Double(offset) / 1000 / track.seconds))
                }
            }
            for await result in group { if let result { fractions[result.0] = result.1 } }
        }
    }

    func setFinished(_ book: PlexMetadata, _ finished: Bool) async {
        guard let server else { return }
        finishedOverrides[book.ratingKey] = finished
        do {
            if finished { try await server.scrobble(book.ratingKey) } else { try await server.unscrobble(book.ratingKey) }
            if !finished { fractions[book.ratingKey] = nil }
        } catch {
            finishedOverrides[book.ratingKey] = nil
            errorMessage = error.localizedDescription
        }
    }

    func isInReadingList(_ book: PlexMetadata) -> Bool { readingList.contains(book.ratingKey) }

    func toggleReadingList(_ book: PlexMetadata) {
        if let index = readingList.firstIndex(of: book.ratingKey) { readingList.remove(at: index) } else { readingList.append(book.ratingKey) }
        defaults.set(readingList, forKey: "tv.readingList")
    }

    var readingListBooks: [PlexMetadata] { readingList.compactMap { id in books.first { $0.ratingKey == id } } }
    var finishedBooks: [PlexMetadata] { books.filter { isFinished($0) } }

    // MARK: Search

    struct SearchResults {
        var books: [PlexMetadata] = []
        var albums: [PlexMetadata] = []
        var artists: [PlexMetadata] = []
        var songs: [PlexMetadata] = []
        var isEmpty: Bool { books.isEmpty && albums.isEmpty && artists.isEmpty && songs.isEmpty }
    }

    func search(_ query: String) async -> SearchResults {
        guard let server, query.trimmingCharacters(in: .whitespaces).count > 1,
              let hubs = try? await server.search(query, section: nil) else { return SearchResults() }
        let bookSections = Set(bookSectionIDs), musicSections = Set(musicSectionIDs)
        func inMusic(_ item: PlexMetadata) -> Bool { item.librarySectionID.map(musicSections.contains) ?? true }
        let bookIDs = Set(books.map(\.ratingKey))
        var result = SearchResults()
        for hub in hubs {
            for item in hub.metadata {
                switch item.type {
                case "album":
                    if bookIDs.contains(item.ratingKey) || (item.librarySectionID.map(bookSections.contains) ?? false) { result.books.append(item) }
                    else if inMusic(item) { result.albums.append(item) }
                case "artist":
                    if item.librarySectionID.map(musicSections.contains) ?? false { result.artists.append(item) }
                case "track":
                    if inMusic(item) { result.songs.append(item) }
                default: break
                }
            }
        }
        return result
    }
}
