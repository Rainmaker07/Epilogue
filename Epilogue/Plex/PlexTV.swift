import Foundation

/// Account-level Plex API (plex.tv): PIN sign-in, user and server discovery.
enum PlexTV {
    /// `strong: false` gives the short code that is typed in at plex.tv/link (used on Apple TV).
    static func createPin(strong: Bool = true) async throws -> PlexPin {
        let url = URL(string: "https://plex.tv/api/v2/pins?strong=\(strong)")!
        return try await PlexHTTP.decode(PlexPin.self, PlexHTTP.request(url, method: "POST"))
    }

    static func checkPin(id: Int) async throws -> PlexPin {
        let url = URL(string: "https://plex.tv/api/v2/pins/\(id)")!
        return try await PlexHTTP.decode(PlexPin.self, PlexHTTP.request(url))
    }

    /// The page where the user approves Epilogue with their Plex account.
    static func authURL(for pin: PlexPin) -> URL {
        let query = PlexHTTP.query([
            ("clientID", PlexIdentity.clientIdentifier),
            ("code", pin.code),
            ("context[device][product]", PlexIdentity.product),
        ])
        return URL(string: "https://app.plex.tv/auth#?\(query)")!
    }

    static func user(token: String) async throws -> PlexUser {
        let url = URL(string: "https://plex.tv/api/v2/user")!
        return try await PlexHTTP.decode(PlexUser.self, PlexHTTP.request(url, token: token))
    }

    static func servers(token: String) async throws -> [PlexResource] {
        let url = URL(string: "https://clients.plex.tv/api/v2/resources?includeHttps=1&includeRelay=1&includeIPv6=1")!
        let resources = try await PlexHTTP.decode([PlexResource].self, PlexHTTP.request(url, token: token))
        PlexRelay.remember(resources.flatMap(\.connections))
        return resources.filter(\.isServer)
    }

    /// Tries every advertised connection in parallel and returns the best one that answers.
    static func bestConnection(for resource: PlexResource, fallbackToken: String) async -> URL? {
        let token = resource.accessToken ?? fallbackToken
        let candidates = resource.connections.compactMap { connection -> (Int, URL)? in
            guard let url = URL(string: connection.uri) else { return nil }
            return (connection.priority, url)
        }
        return await withTaskGroup(of: (priority: Int, url: URL?).self) { group in
            for (priority, url) in candidates {
                group.addTask {
                    (priority, await PlexServer.isReachable(url, token: token) ? url : nil)
                }
            }
            var waiting = candidates.map { $0.0 }
            var best: (priority: Int, url: URL)?
            for await result in group {
                if let index = waiting.firstIndex(of: result.priority) { waiting.remove(at: index) }
                if let url = result.url, best.map({ result.priority < $0.priority }) ?? true {
                    best = (result.priority, url)
                }
                // Nothing still being tried can beat this one: don't sit out the timeouts of dead addresses.
                if let best, waiting.allSatisfy({ $0 >= best.priority }) {
                    group.cancelAll()
                    break
                }
            }
            return best?.url
        }
    }
}
