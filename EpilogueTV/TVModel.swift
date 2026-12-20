import Foundation
import Observation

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
    private(set) var bookSectionID: String?
    private(set) var musicSectionID: String?
    private(set) var books: [PlexMetadata] = []
    private(set) var musicAlbums: [PlexMetadata] = []
    private(set) var isLoading = false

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
        bookSectionID = defaults.string(forKey: "tv.bookSection")
        musicSectionID = defaults.string(forKey: "tv.musicSection")
        if bookSectionID == nil && musicSectionID == nil {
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

    func chooseLibraries(books bookID: String?, music musicID: String?) {
        bookSectionID = bookID
        musicSectionID = musicID
        defaults.set(bookID, forKey: "tv.bookSection")
        defaults.set(musicID, forKey: "tv.musicSection")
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
        if let id = bookSectionID {
            if let items = try? await server.cachedLibraryItems(section: id, type: .album) {
                books = items.sorted { ($0.titleSort ?? $0.title).localizedStandardCompare($1.titleSort ?? $1.title) == .orderedAscending }
            } else { ok = false }
        }
        if let id = musicSectionID {
            if let items = try? await server.cachedLibraryItems(section: id, type: .album) {
                musicAlbums = items.sorted { ($0.titleSort ?? $0.title).localizedStandardCompare($1.titleSort ?? $1.title) == .orderedAscending }
            } else { ok = false }
        }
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
}
