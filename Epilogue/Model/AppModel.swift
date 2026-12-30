import Foundation
import Observation
import UIKit
import WidgetKit

/// Everything Epilogue knows about your account, server and library.
@MainActor @Observable
final class AppModel {
    enum Phase: Equatable {
        case launching, signedOut, choosingServer, choosingLibrary, ready
    }

    var phase: Phase = .launching
    var errorMessage: String?
    /// The full-screen player is open (it then shows the errors).
    var isPlayerOpen = false

    private(set) var user: PlexUser?
    private(set) var server: PlexServer?
    /// The audiobook libraries combined in the app (one or more).
    private(set) var libraryIDs: [String] = []
    private(set) var libraryTitles: [String] = []
    var libraryID: String? { libraryIDs.first }
    var libraryTitle: String? { libraryTitles.isEmpty ? nil : libraryTitles.joined(separator: ", ") }
    @ObservationIgnored private var authorRemap: [String: String] = [:]
    private(set) var servers: [PlexResource] = []
    private(set) var sections: [PlexDirectory] = []
    private(set) var books: [Book] = [] {
        didSet { bookIndex = Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }); seriesCache = nil; recentCache = nil; continueCache = nil; genreCache = nil; authorCounts = nil }
    }
    @ObservationIgnored private var bookIndex: [String: Book] = [:]
    @ObservationIgnored private var authorIndex: [String: Author] = [:]
    @ObservationIgnored private var seriesCache: [SeriesGroup]?
    @ObservationIgnored private var recentCache: [Book]?
    @ObservationIgnored private var continueCache: [Book]?
    @ObservationIgnored private var continueRevision = -1
    @ObservationIgnored private var genreCache: [String]?
    @ObservationIgnored private var authorCounts: [String: Int]?
    private(set) var authors: [Author] = [] {
        didSet { authorIndex = Dictionary(authors.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
    }
    private(set) var isRefreshing = false
    private(set) var isLoadingServers = false
    private(set) var mode: AppMode = AppMode(rawValue: UserDefaults.standard.string(forKey: "app.mode") ?? "") ?? .audiobooks

    let overlays = OverlayStore()
    let progress = ProgressStore()
    let downloads = DownloadManager()
    let stats = StatsStore()
    let music = MusicLibrary()
    let lastfm = LastFMClient()
    let bookmarks = BookmarkStore()
    @ObservationIgnored let cloud: CloudSync
    /// Progress on its way to Plex.
    @ObservationIgnored let reports = PlexReports()
    let indexer = MetadataIndexer()
    let home = HomeLayoutStore()
    /// A book to open the page of (tapped in the iPhone's search).
    var requestedBookID: String?
    private(set) var playlistGroups: [SeriesGroup] = []

    @ObservationIgnored private var albums: [PlexMetadata] = []
    @ObservationIgnored private var artists: [PlexMetadata] = []
    @ObservationIgnored private var lastWidgetBooks: [WidgetBook] = []
    /// A book is about to be marked as finished or unplayed (the player lets go of it, or it would save its old position over the change).
    @ObservationIgnored var onMarkBook: ((String) -> Void)?
    /// The account or server is being left: players have to stop.
    @ObservationIgnored var onLeaveServer: (() -> Void)?
    /// The server was found at another address, or another one was chosen.
    @ObservationIgnored var onServerChange: ((PlexServer) -> Void)?
    @ObservationIgnored private var reconnecting: Task<Void, Never>?
    @ObservationIgnored private var accountToken: String?
    private let defaults = UserDefaults.standard

    init() {
        cloud = CloudSync(overlays: overlays, progress: progress, bookmarks: bookmarks, stats: stats, home: home)
        cloud.onRemoteChange = { [weak self] in self?.rebuildBooks() }
        music.onError = { [weak self] message in self?.errorMessage = message }
        indexer.onNarratorsChanged = { [weak self] in self?.rebuildBooks() }
        reports.server = { [weak self] in self?.server }
        downloads.server = { [weak self] in self?.server }
        downloads.reconnect = { [weak self] in await self?.recoverConnection() }
    }

    // MARK: - Lifecycle

    func bootstrap() async {
        cloud.start()
        accountToken = Keychain.get("plex.accountToken")
        guard let accountToken else { phase = .signedOut; return }
        Task { user = try? await PlexTV.user(token: accountToken) }

        guard let saved = savedServer() else {
            phase = .choosingServer
            await loadServers()
            return
        }
        server = saved
        music.server = saved
        home.adoptOldReadingList(key: key)
        indexer.adoptOldNarrators(key: key)
        libraryIDs = storedLibraryIDs(defaults, idsKey: "plex.libraryIDs", legacyKey: "plex.libraryID")
        libraryTitles = defaults.stringArray(forKey: "plex.libraryTitles")
            ?? defaults.string(forKey: "plex.libraryTitle").map { [$0] } ?? []
        if !libraryIDs.isEmpty {
            await loadCachedLibrary()
            Task { await loadPlaylistGroups(preferCache: true) }
        }
        phase = libraryIDs.isEmpty ? .choosingLibrary : .ready
        // Music can be a much bigger library: it loads alongside instead of holding up the audiobooks.
        Task { await music.loadCached() }
        if isOnline { await reconnectIfNeeded() }
        // Learns which addresses are Plex's relay, and leaves it if there's a direct way by now.
        Task {
            guard isOnline, (try? await PlexTV.servers(token: accountToken)) != nil,
                  PlexRelay.isRelay(server?.baseURL) else { return }
            await reconnectIfNeeded()
        }
        Task { await downloads.resume() }
        if phase == .ready { await refresh() } else { await loadSections() }
    }

    func signIn(token: String) async {
        accountToken = token
        Keychain.set(token, for: "plex.accountToken")
        user = try? await PlexTV.user(token: token)
        phase = .choosingServer
        await loadServers()
    }

    func signOut() {
        leaveServer()
        reports.clear()
        LibrarySpotlight.clear()
        LibraryDiskCache.clear()
        Task { await ImagePipeline.shared.clear() }
        Keychain.set(nil, for: "plex.accountToken")
        Keychain.set(nil, for: "plex.serverToken")
        for key in ["plex.server", "plex.libraryID", "plex.libraryTitle", "plex.libraryIDs", "plex.libraryTitles"] { defaults.removeObject(forKey: key) }
        accountToken = nil
        user = nil
        server = nil
        music.server = nil
        servers = []
        setMode(.audiobooks)
        libraryIDs = []
        libraryTitles = []
        SharedStorage.saveSnapshot(WidgetSnapshot(books: [], updated: Date()))
        WidgetCenter.shared.reloadAllTimelines()
        phase = .signedOut
    }

    /// Clears everything that belongs to the current server, so nothing of it shows up on the next one.
    private func leaveServer() {
        onLeaveServer?()
        indexer.cancel()
        clearLibrary()
        sections = []
        music.clear()
    }

    private func clearLibrary() {
        books = []
        authors = []
        albums = []
        artists = []
        authorRemap = [:]
        playlistGroups = []
        plexFractions = [:]
        lastWidgetBooks = []
        lastRefresh = .distantPast
    }

    // MARK: - Server & library selection

    func loadServers() async {
        guard let accountToken else { return }
        isLoadingServers = true
        defer { isLoadingServers = false }
        do {
            servers = try await PlexTV.servers(token: accountToken)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func connect(to resource: PlexResource) async -> Bool {
        guard let accountToken else { return false }
        guard let url = await PlexTV.bestConnection(for: resource, fallbackToken: accountToken) else {
            errorMessage = PlexError.noReachableConnection.localizedDescription
            return false
        }
        let connected = PlexServer(
            name: resource.name,
            machineIdentifier: resource.clientIdentifier,
            baseURL: url,
            token: resource.accessToken ?? accountToken
        )
        if server?.machineIdentifier != connected.machineIdentifier { leaveServer() } else { clearLibrary() }
        save(server: connected)
        libraryIDs = []
        libraryTitles = []
        defaults.removeObject(forKey: "plex.libraryTitle")
        defaults.removeObject(forKey: "plex.libraryTitles")
        defaults.removeObject(forKey: "plex.libraryID")
        defaults.removeObject(forKey: "plex.libraryIDs")
        phase = .choosingLibrary
        await loadSections()
        return true
    }

    func loadSections() async {
        guard let server else { return }
        do {
            sections = try await server.sections().filter { $0.type == "artist" }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func selectLibraries(_ chosen: [PlexDirectory]) async {
        guard !chosen.isEmpty else { return }
        libraryIDs = chosen.map(\.key)
        libraryTitles = chosen.map(\.title)
        defaults.set(libraryIDs, forKey: "plex.libraryIDs")
        defaults.set(libraryTitles, forKey: "plex.libraryTitles")
        defaults.removeObject(forKey: "plex.libraryID")
        defaults.removeObject(forKey: "plex.libraryTitle")
        clearLibrary()
        phase = .ready
        await refresh()
    }

    func switchServer() async {
        phase = .choosingServer
        await loadServers()
    }

    func switchLibrary() async {
        phase = .choosingLibrary
        await loadSections()
    }

    /// Home vs. away: the best address for the server changes, so re-resolve it when the saved one is unreachable.
    func reconnectIfNeeded() async {
        // Several parts of the app notice a dead address at the same moment: look it up once.
        if let reconnecting { return await reconnecting.value }
        let task = Task { await findServer() }
        reconnecting = task
        await task.value
        reconnecting = nil
        Task { await reports.deliver() }
    }

    /// A stream broke off: waits a little for the network to return, then makes sure the server's address still works.
    func recoverConnection() async {
        // Without sound the system would put the app to sleep before it's done.
        var background = UIBackgroundTaskIdentifier.invalid
        background = UIApplication.shared.beginBackgroundTask {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
        for _ in 0..<20 where !NetworkMonitor.isOnlineNow { try? await Task.sleep(for: .seconds(1)) }
        await reconnectIfNeeded()
    }

    // MARK: - Addresses added by hand

    private func addressKey(_ server: PlexServer) -> String { "plex.addresses.\(server.machineIdentifier)" }

    /// Addresses you added for the current server, tried whenever the one in use stops answering.
    var savedAddresses: [URL] {
        guard let server else { return [] }
        return (defaults.stringArray(forKey: addressKey(server)) ?? []).compactMap { URL(string: $0) }
    }

    func removeAddress(_ url: URL) {
        guard let server else { return }
        defaults.set(savedAddresses.map(\.absoluteString).filter { $0 != url.absoluteString }, forKey: addressKey(server))
    }

    /// Connects to the current server at this address and remembers it. Returns what went wrong, or nil.
    func useAddress(_ url: URL) async -> String? {
        guard let current = server else { return "Choose a server first." }
        guard let found = await PlexServer.identity(url, timeout: 8) else { return "Nothing answered at that address." }
        guard found == current.machineIdentifier else { return "A different server answers there. Choose it in the list of servers instead." }
        guard await PlexServer.isReachable(url, token: current.token, timeout: 8) else { return "The server there didn't accept your account." }
        guard server?.machineIdentifier == current.machineIdentifier else { return nil }
        if !savedAddresses.contains(url) {
            defaults.set(savedAddresses.map(\.absoluteString) + [url.absoluteString], forKey: addressKey(current))
        }
        var updated = current
        updated.baseURL = url
        save(server: updated)
        await checkConnection()
        return nil
    }

    private func findServer() async {
        guard let current = server, let accountToken else { return }
        // The relay answers from anywhere, so it counts only when nothing direct does: look again each time.
        if !PlexRelay.isRelay(current.baseURL),
           await PlexServer.isReachable(current.baseURL, token: current.token, timeout: 3) { return }
        for url in savedAddresses where url != current.baseURL {
            guard await PlexServer.identity(url, timeout: 2) == current.machineIdentifier,
                  server?.machineIdentifier == current.machineIdentifier else { continue }
            var updated = current
            updated.baseURL = url
            save(server: updated)
            return
        }
        guard let resources = try? await PlexTV.servers(token: accountToken),
              let resource = resources.first(where: { $0.clientIdentifier == current.machineIdentifier }),
              let url = await PlexTV.bestConnection(for: resource, fallbackToken: accountToken) else { return }
        var updated = current
        updated.baseURL = url
        updated.token = resource.accessToken ?? current.token
        // Signed out, switched, or nothing new: leave things as they are.
        guard updated != current, server?.machineIdentifier == current.machineIdentifier else { return }
        save(server: updated)
    }

    func setMode(_ newMode: AppMode) {
        mode = newMode
        defaults.set(newMode.rawValue, forKey: "app.mode")
    }

    private func save(server: PlexServer) {
        if let old = self.server, old.machineIdentifier == server.machineIdentifier {
            PlexStreamLoader.serverMoved(from: old.baseURL, to: server.baseURL)
        }
        self.server = server
        music.server = server
        Keychain.set(server.token, for: "plex.serverToken")
        var stored = server
        stored.token = ""
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: "plex.server") }
        onServerChange?(server)
    }

    private func savedServer() -> PlexServer? {
        guard let data = defaults.data(forKey: "plex.server"),
              var stored = try? JSONDecoder().decode(PlexServer.self, from: data),
              let token = Keychain.get("plex.serverToken") else { return nil }
        stored.token = token
        return stored
    }

    // MARK: - Library data

    /// True when the device has a network connection.
    var isOnline: Bool { NetworkMonitor.shared.isOnline }

    enum ServerConnection { case checking, connected, unreachable }
    private(set) var serverConnection: ServerConnection = .checking

    /// Asks the Plex server whether it answers right now (drives the dot in the mode pill).
    func checkConnection() async {
        guard isOnline, let server else { serverConnection = .unreachable; return }
        var reachable = await PlexServer.isReachable(server.baseURL, token: server.token, timeout: 4)
        if !reachable, serverConnection != .unreachable {
            await reconnectIfNeeded()
            guard let found = self.server else { return }
            reachable = await PlexServer.isReachable(found.baseURL, token: found.token, timeout: 4)
        }
        serverConnection = reachable ? .connected : .unreachable
    }

    /// Shows the last saved copy of the library immediately, with no network needed.
    func loadCachedLibrary() async {
        guard let server, !libraryIDs.isEmpty, albums.isEmpty else { return }
        let ids = libraryIDs
        var cachedAlbums: [PlexMetadata] = []
        var cachedArtists: [PlexMetadata] = []
        for id in ids {
            async let albumList = server.cachedItemsAsync("\(id)-type\(PlexServer.MetadataType.album.rawValue)")
            async let artistList = server.cachedItemsAsync("\(id)-type\(PlexServer.MetadataType.artist.rawValue)")
            guard let a = await albumList, let b = await artistList else { return }
            cachedAlbums += a
            cachedArtists += b
        }
        guard albums.isEmpty, ids == libraryIDs else { return }
        apply(albums: PlexServer.unique(cachedAlbums), artists: PlexServer.unique(cachedArtists))
    }

    private func apply(albums newAlbums: [PlexMetadata], artists newArtists: [PlexMetadata]) {
        // Nothing changed on the server: leave the screens alone.
        if newAlbums == albums, newArtists == artists { updateWidgets(); return }
        albums = newAlbums
        artists = newArtists
        // The same author in several libraries is shown once.
        var byName: [String: String] = [:]
        var remap: [String: String] = [:]
        var merged: [Author] = []
        for author in newArtists.map(Author.init(plex:)) {
            let name = author.name.lowercased()
            if let primary = byName[name] {
                remap[author.id] = primary
            } else {
                byName[name] = author.id
                merged.append(author)
            }
        }
        authorRemap = remap
        authors = merged.sorted {
            $0.sortName.localizedStandardCompare($1.sortName) == .orderedAscending
        }
        rebuildBooks()
        updateWidgets()
    }

    @ObservationIgnored private var lastRefresh = Date.distantPast

    func refresh(force: Bool = true) async {
        guard let server, !libraryIDs.isEmpty else { return }
        if !force, Date().timeIntervalSince(lastRefresh) < 120 { return }
        if !isOnline {
            await loadCachedLibrary()
            return
        }
        let ids = libraryIDs
        isRefreshing = true
        lastRefresh = Date()
        defer { isRefreshing = false }
        do {
            let (newAlbums, newArtists) = try await server.albumsAndArtists(sections: ids)
            // Another library or server was chosen while this was loading.
            guard ids == libraryIDs, server.machineIdentifier == self.server?.machineIdentifier else { return }
            apply(albums: newAlbums, artists: newArtists)
            prefetchCovers()
            indexer.refresh(model: self, force: false)
            Task { await loadPlaylistGroups() }
            Task { await loadPlexProgress() }
        } catch {
            guard ids == libraryIDs else { return }
            lastRefresh = .distantPast      // try again the next time the app opens
            if books.isEmpty { errorMessage = error.localizedDescription }
        }
    }

    /// Saves every cover and author picture to disk in the background, so browsing works offline.
    func prefetchCovers() {
        guard let server else { return }
        // The largest size is saved: it serves every smaller one instantly, including the book page and player.
        let urls = books.compactMap { server.imageURL($0.thumb, size: 1024) }
            + authors.compactMap { server.imageURL($0.thumb, size: 512) }
        Task.detached(priority: .utility) { await ImagePipeline.shared.prefetch(urls) }
    }

    /// Publishes the shelf shown by Home Screen and Lock Screen widgets.
    func updateWidgets() {
        guard server != nil, !books.isEmpty else { return }
        let shelf = Array((continueListening.isEmpty ? recentlyAdded : continueListening).prefix(4))
        let entries: [(WidgetBook, URL?)] = shelf.map { book in
            let item = WidgetBook(
                id: book.id,
                title: book.title,
                author: book.author,
                fraction: progressFraction(book),
                remaining: remainingTime(book).map { TimeFormat.duration($0) + " left" },
                cover: "cover-\(book.id).jpg"
            )
            return (item, imageURL(book.thumb, size: 300))
        }
        // Widgets may only refresh so many times a day, so only do it when there's something new.
        guard entries.map({ $0.0 }) != lastWidgetBooks else { return }
        lastWidgetBooks = entries.map { $0.0 }
        Task {
            for (item, url) in entries {
                guard let name = item.cover, !SharedStorage.coverExists(name), let url else { continue }
                if let image = await ImagePipeline.shared.image(for: url) { SharedStorage.saveCover(image, name: name) }
            }
            SharedStorage.saveSnapshot(WidgetSnapshot(books: entries.map { $0.0 }, updated: Date()))
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// Reloads one book with its full metadata (list responses truncate tags).
    func reloadBook(_ id: String) async {
        guard isOnline, let server, let fresh = try? await server.metadata(id),
              server.machineIdentifier == self.server?.machineIdentifier else { return }
        if let index = albums.firstIndex(where: { $0.ratingKey == id }) {
            guard albums[index] != fresh else { return }
            albums[index] = fresh
        } else {
            albums.append(fresh)
        }
        // Usually only this book changed: swap it in place instead of rebuilding and sorting the whole library.
        let updated = makeBook(fresh)
        if let index = books.firstIndex(where: { $0.id == id }), books[index].sortTitle == updated.sortTitle {
            if books[index] != updated { books[index] = updated }
        } else {
            rebuildBooks()
        }
    }

    private func makeBook(_ item: PlexMetadata) -> Book {
        var book = Book(plex: item, overlay: overlays.overlay(for: key(item.ratingKey)))
        book.embeddedNarrators = indexer.embeddedNarrators[key(item.ratingKey)] ?? []
        if let id = book.authorID, let primary = authorRemap[id] { book.authorID = primary }
        return book
    }

    func rebuildBooks() {
        let built = albums.map(makeBook)
            .sorted { $0.sortTitle.localizedStandardCompare($1.sortTitle) == .orderedAscending }
        if built != books { books = built }
        LibrarySpotlight.update(books)
    }

    func key(_ ratingKey: String) -> String {
        "\(server?.machineIdentifier ?? "local"):\(ratingKey)"
    }

    func imageURL(_ path: String?, size: Int = 400) -> URL? {
        server?.imageURL(path, size: size)
    }

    // MARK: - Queries

    func book(_ id: String) -> Book? { _ = books; return bookIndex[id] }
    /// The book behind a key that includes the server, if it's from this one.
    func book(key: String) -> Book? {
        guard let server, key.hasPrefix(server.machineIdentifier + ":") else { return nil }
        return book(String(key.dropFirst(server.machineIdentifier.count + 1)))
    }

    func author(_ id: String) -> Author? { _ = authors; return authorIndex[id] }
    func books(byAuthor id: String) -> [Book] {
        books.filter { $0.authorID == id }.sorted(by: Self.seriesOrder)
    }

    /// Number of books per author, counted once until the library changes.
    func bookCount(byAuthor id: String) -> Int {
        let list = books
        if let authorCounts { return authorCounts[id] ?? 0 }
        var counts: [String: Int] = [:]
        for book in list { if let author = book.authorID { counts[author, default: 0] += 1 } }
        authorCounts = counts
        return counts[id] ?? 0
    }

    /// Series groups, cached until the library changes (grouping and sorting the whole library is not free).
    var series: [SeriesGroup] {
        _ = books   // keeps views observing the library
        if let seriesCache { return seriesCache }
        let built = Dictionary(grouping: books.filter { $0.series != nil }, by: { $0.series ?? "" })
            .map { SeriesGroup(name: $0.key, books: $0.value.sorted(by: Self.seriesOrder)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        seriesCache = built
        return built
    }

    /// Books newest first, cached until the library changes.
    var recentlyAddedBooks: [Book] {
        _ = books
        if let recentCache { return recentCache }
        let built = books.sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }
        recentCache = built
        return built
    }

    /// Plex audio playlists whose items are books from this library, in playlist order.
    func loadPlaylistGroups(preferCache: Bool = false) async {
        guard let server else { return }
        // Couldn't be fetched: keep showing the ones already there.
        guard let playlists = try? await server.cachedPlaylists(preferCache: preferCache) else { return }
        let ids = libraryIDs
        // Song playlists (often thousands of items) are remembered, so they aren't fetched again on every refresh.
        let skipKey = "plex.songPlaylists"
        let known = Set(defaults.stringArray(forKey: skipKey) ?? [])
        var skipped: [String] = []
        var groups: [SeriesGroup] = []
        for playlist in playlists {
            let stamp = [server.machineIdentifier, playlist.ratingKey, "\(playlist.updatedAt ?? 0)",
                         "\(playlist.leafCount ?? 0)", ids.joined(separator: ",")].joined(separator: "|")
            if known.contains(stamp) { skipped.append(stamp); continue }
            guard let items = try? await server.cachedPlaylistItems(playlist.ratingKey, preferCache: preferCache) else { continue }
            var seen = Set<String>()
            var ordered: [Book] = []
            var matched = 0
            for item in items {
                guard let id = item.parentRatingKey, let match = book(id) else { continue }
                matched += 1
                if seen.insert(id).inserted { ordered.append(match) }
            }
            // Playlists of songs from the music library don't match any book and are left out.
            if !ordered.isEmpty, matched * 2 >= items.count {
                groups.append(SeriesGroup(name: playlist.title, books: ordered, isPlaylist: true, playlistID: playlist.ratingKey))
            } else if ordered.isEmpty, !items.isEmpty, !books.isEmpty {
                skipped.append(stamp)
            }
        }
        guard ids == libraryIDs, server.machineIdentifier == self.server?.machineIdentifier else { return }
        if !playlists.isEmpty { defaults.set(skipped, forKey: skipKey) }
        playlistGroups = groups.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func series(named name: String) -> SeriesGroup? {
        series.first { $0.name == name }
    }

    static func seriesOrder(_ a: Book, _ b: Book) -> Bool {
        let ia = a.seriesIndex.flatMap(Double.init) ?? .infinity
        let ib = b.seriesIndex.flatMap(Double.init) ?? .infinity
        if ia != ib { return ia < ib }
        if a.year != b.year { return (a.year ?? .max) < (b.year ?? .max) }
        return a.sortTitle.localizedStandardCompare(b.sortTitle) == .orderedAscending
    }

    /// Checks the server connection and an actual audio request, and describes the result in plain text.
    func testConnection() async -> String {
        guard let server else { return "Not connected to a server." }
        let base = server.baseURL
        var lines = ["Address: \(base.scheme ?? "?")://\(base.host ?? "?"):\(base.port.map(String.init) ?? "default")"]
        let started = Date()
        let reachable = await PlexServer.isReachable(base, token: server.token, timeout: 8)
        lines.append("Server answers: \(reachable ? "yes" : "no") (\(Int(Date().timeIntervalSince(started) * 1000)) ms)")
        if let book = books.first, let tracks = try? await tracks(for: book, preferCache: false), let part = tracks.first?.part {
            let begun = Date()
            let result = await PlexHTTP.probe(server.streamURL(partKey: part.key))
            lines.append("Audio request (\(book.title)): \(result) (\(Int(Date().timeIntervalSince(begun) * 1000)) ms)")
        } else {
            lines.append("Audio request: no book to test with")
        }
        return lines.joined(separator: "\n")
    }

    /// Reads where you are in each started book from Plex, so the rings and "time left" are right even on a new device.
    func loadPlexProgress() async {
        guard let server else { return }
        for book in continueListening.prefix(20) where progress.record(for: key(book.id)) == nil && book.trackCount <= 1 {
            if let tracks = try? await server.cachedChildren(book.id) { notePlexProgress(book.id, tracks: tracks) }
        }
    }

    /// Progress read from Plex (what other devices played), used when there is no local record.
    private(set) var plexFractions: [String: Double] = [:] { didSet { continueCache = nil } }

    func notePlexProgress(_ id: String, tracks: [PlexMetadata]) {
        let total = tracks.reduce(0) { $0 + $1.seconds }
        guard total > 0 else { return }
        var done = 0.0
        for track in tracks {
            // A position inside the file wins: it's being listened to again.
            if let offset = track.viewOffset, offset > 0 { done += TimeInterval(offset) / 1000 }
            else if (track.viewCount ?? 0) > 0 { done += track.seconds }
        }
        let fraction = min(1, done / total)
        if plexFractions[id] != fraction { plexFractions[id] = fraction }
    }

    func progressFraction(_ book: Book) -> Double {
        let record = progress.record(for: key(book.id))
        if book.isFinished {
            // Plex keeps a finished book marked as played. Started again on this device since then: show the new progress.
            if let record, !record.finished, record.position > 0,
               record.updatedAt > (book.lastViewedAt ?? .distantPast).addingTimeInterval(-120) { return record.fraction }
            return 1
        }
        if let record {
            return record.finished ? 1 : record.fraction
        }
        if book.trackCount <= 1, let fraction = plexFractions[book.id] { return fraction }
        if book.trackCount > 1 { return Double(book.viewedTrackCount) / Double(book.trackCount) }
        return 0
    }

    func isFinished(_ book: Book) -> Bool { progressFraction(book) >= 0.995 }

    func lastPlayed(_ book: Book) -> Date? {
        let local = progress.record(for: key(book.id))?.updatedAt
        switch (local, book.lastViewedAt) {
        case let (a?, b?): return max(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        default: return nil
        }
    }

    func remainingTime(_ book: Book) -> TimeInterval? {
        guard let record = progress.record(for: key(book.id)), record.duration > 0 else { return nil }
        return max(0, record.duration - record.position)
    }

    /// Started, unfinished books, last played first. Cached, because the mini player and widgets ask for it all the time.
    var continueListening: [Book] {
        // Read these even when the cache answers, so views keep following them.
        _ = books; _ = plexFractions; _ = progress.records
        if let continueCache, continueRevision == progress.revision { return continueCache }
        let built = startedBooks()
        continueCache = built
        continueRevision = progress.revision
        return built
    }

    private func startedBooks() -> [Book] {
        books.filter { book in
            let fraction = progressFraction(book)
            return fraction < 0.995 && (fraction > 0 || book.lastViewedAt != nil)
        }
        .sorted { (lastPlayed($0) ?? .distantPast) > (lastPlayed($1) ?? .distantPast) }
    }

    var downloadedBooks: [Book] {
        books.filter { downloads.isDownloaded(key($0.id)) }
    }

    var genres: [String] {
        let list = books
        if let genreCache { return genreCache }
        let built = Array(Set(list.flatMap(\.genres))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        genreCache = built
        return built
    }

    var recentlyAdded: [Book] {
        Array(recentlyAddedBooks.prefix(20))
    }

    // MARK: - Playback support

    /// Chapters/tracks of a book. Saved copies are used when offline, or when `preferCache` is set.
    func tracks(for book: Book, preferCache: Bool = false) async throws -> [PlexMetadata] {
        guard let server else { throw PlexError.notSignedIn }
        let loaded = try await server.cachedChildren(book.id, preferCache: preferCache)
        notePlexProgress(book.id, tracks: loaded.filter { $0.part != nil })
        return loaded
            .filter { $0.part != nil }
            .sorted { ($0.parentIndex ?? 1, $0.index ?? 0) < ($1.parentIndex ?? 1, $1.index ?? 0) }
    }

    /// The same for starting playback: a downloaded book doesn't wait for the server, only a moment for a newer position.
    func tracksForPlayback(of book: Book) async throws -> [PlexMetadata] {
        guard downloads.isDownloaded(key(book.id)),
              let saved = try? await tracks(for: book, preferCache: true), !saved.isEmpty else { return try await tracks(for: book) }
        // Plex doesn't know yet what was listened to here: it has nothing newer.
        guard isOnline, reports.isDelivered(book: book.id) else { return saved }
        let fresh = await withTaskGroup(of: [PlexMetadata]?.self) { group in
            group.addTask { try? await self.tracks(for: book) }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        return fresh ?? saved
    }

    /// Where to resume: the newer of Plex's per-track progress and Epilogue's own record.
    func resumePosition(for book: Book, tracks: [PlexMetadata]) -> TimeInterval {
        Self.resumePosition(tracks: tracks, record: progress.record(for: key(book.id)))
    }

    static func resumePosition(tracks: [PlexMetadata], record: ProgressRecord?) -> TimeInterval {
        var offsets: [TimeInterval] = []
        var total: TimeInterval = 0
        for track in tracks {
            offsets.append(total)
            total += track.seconds
        }

        var plexPosition: TimeInterval = 0
        var plexDate = Date.distantPast
        if let latest = tracks.indices.max(by: { (tracks[$0].lastViewedAt ?? 0) < (tracks[$1].lastViewedAt ?? 0) }),
           let viewedAt = tracks[latest].lastViewedAt, viewedAt > 0 {
            plexDate = Date(timeIntervalSince1970: TimeInterval(viewedAt))
            if let offset = tracks[latest].viewOffset, offset > 0 {
                plexPosition = offsets[latest] + TimeInterval(offset) / 1000
            } else if (tracks[latest].viewCount ?? 0) > 0, latest + 1 < offsets.count {
                plexPosition = offsets[latest + 1]
            }
        }

        var position = plexPosition
        if let record, record.updatedAt > plexDate {
            position = record.finished ? 0 : record.position
        }
        return position >= total - 5 ? 0 : position
    }

    func setFinished(_ book: Book, finished: Bool) async {
        guard let server else { return }
        onMarkBook?(book.id)
        // Goes in line behind the player's last position, or that would arrive later and undo it. Also works offline.
        reports.add(PlexReport(
            kind: finished ? .finished : .unfinished, machine: server.machineIdentifier, id: book.id, book: book.id
        ))
        if finished {
            let duration = progress.record(for: key(book.id))?.duration ?? book.duration ?? 0
            progress.update(key(book.id), position: duration, duration: duration, finished: true)
        } else {
            progress.remove(key(book.id))
        }
        if finished { removeIfFinished(book) }
        await reports.deliver()
        await reloadBook(book.id)
    }

    // MARK: - Series and downloads by themselves (off unless turned on in Settings)

    static let playNextKey = "series.playNext"
    static let downloadNextKey = "downloads.nextInSeries"
    static let removeFinishedKey = "downloads.removeFinished"

    func removeIfFinished(_ book: Book) {
        guard defaults.bool(forKey: Self.removeFinishedKey), downloads.isDownloaded(key(book.id)) else { return }
        downloads.remove(key(book.id))
    }

    func downloadNext(after book: Book) {
        guard defaults.bool(forKey: Self.downloadNextKey), let next = nextInSeries(after: book),
              downloads.state(for: key(next.id)) == .notDownloaded else { return }
        Task { await downloads.download(next, model: self) }
    }

    // MARK: - Editing

    func saveBook(
        _ book: Book,
        draft: BookDraft,
        coverData: Data?,
        trackTitles: [String: String],
        tracks: [PlexMetadata]
    ) async throws {
        guard let server else { throw PlexError.notSignedIn }
        let section = await sectionID(of: book.id, known: book.sectionID)

        var edit = PlexEdit()
        if draft.title != book.title { edit.set("title", draft.title) }
        if draft.sortTitle != book.sortTitle { edit.set("titleSort", draft.sortTitle) }
        if draft.summary != book.summary { edit.set("summary", draft.summary) }
        if draft.publisher != (book.publisher ?? "") { edit.set("studio", draft.publisher) }
        let newDate = draft.hasReleaseDate ? TimeFormat.plexDay.string(from: draft.releaseDate) : ""
        if newDate != (book.releaseDate ?? "") {
            edit.set("originallyAvailableAt", newDate)
            edit.set("year", newDate.isEmpty ? "" : String(newDate.prefix(4)))
        }
        if draft.genres != book.genres { edit.setTags("genre", new: draft.genres, old: book.genres) }
        if draft.collections != book.collections {
            edit.setTags("collection", new: draft.collections, old: book.collections)
        }
        try await server.edit(section: section, type: .album, id: book.id, edit)

        for track in tracks {
            guard let newTitle = trackTitles[track.ratingKey], newTitle != track.title else { continue }
            var trackEdit = PlexEdit()
            trackEdit.set("title", newTitle)
            try await server.edit(section: section, type: .track, id: track.ratingKey, trackEdit)
        }

        if let coverData { try await server.uploadPoster(id: book.id, imageData: coverData) }

        overlays.set(draft.overlay, for: key(book.id))
        rebuildBooks()
        await reloadBook(book.id)
    }

    /// The library an item is in. Plex's lists don't always say, and with several libraries a guess could be wrong.
    private func sectionID(of id: String, known: String?) async -> String {
        if let known { return known }
        if libraryIDs.count > 1, let server, let item = try? await server.metadata(id), let section = item.librarySectionID {
            return section
        }
        return libraryID ?? ""
    }

    func saveAuthor(_ author: Author, name: String, sortName: String, summary: String, photoData: Data?) async throws {
        guard let server else { throw PlexError.notSignedIn }
        var edit = PlexEdit()
        if name != author.name { edit.set("title", name) }
        if sortName != author.sortName { edit.set("titleSort", sortName) }
        if summary != author.summary { edit.set("summary", summary) }
        // An author with books in several libraries exists once in each: change them all.
        for id in [author.id] + authorRemap.filter({ $0.value == author.id }).map(\.key) {
            let known = artists.first { $0.ratingKey == id }?.librarySectionID
            try await server.edit(section: await sectionID(of: id, known: known), type: .artist, id: id, edit)
            if let photoData { try await server.uploadPoster(id: id, imageData: photoData) }
        }
        await refresh()
    }
}

/// Editable copy of every book field, Plex-backed and Epilogue-only.
struct BookDraft {
    // Written to Plex
    var title: String
    var sortTitle: String
    var summary: String
    var publisher: String
    var hasReleaseDate: Bool
    var releaseDate: Date
    var genres: [String]
    var collections: [String]
    // Stored by Epilogue
    var subtitle: String
    var authorOverride: String
    var narrators: [String]
    var series: String
    var seriesIndex: String
    var tags: [String]
    var language: String
    var notes: String

    init(_ book: Book) {
        title = book.title
        sortTitle = book.sortTitle
        summary = book.summary
        publisher = book.publisher ?? ""
        let parsed = book.releaseDate.flatMap { TimeFormat.plexDay.date(from: $0) }
        hasReleaseDate = parsed != nil
        releaseDate = parsed ?? Date()
        genres = book.genres
        collections = book.collections
        subtitle = book.overlay.subtitle ?? ""
        authorOverride = book.overlay.authorOverride ?? ""
        narrators = book.overlay.narrators
        series = book.overlay.series ?? ""
        seriesIndex = book.overlay.seriesIndex ?? ""
        tags = book.overlay.tags
        language = book.overlay.language ?? ""
        notes = book.overlay.notes ?? ""
    }

    var overlay: BookOverlay {
        var o = BookOverlay()
        o.subtitle = subtitle.nonEmpty
        o.authorOverride = authorOverride.nonEmpty
        o.narrators = narrators
        o.series = series.nonEmpty
        o.seriesIndex = seriesIndex.nonEmpty
        o.tags = tags
        o.language = language.nonEmpty
        o.notes = notes.nonEmpty
        return o
    }
}
