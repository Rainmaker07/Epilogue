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
        return resources.filter(\.isServer)
    }

    /// Tries every advertised connection in parallel and returns the best one that answers.
    static func bestConnection(for resource: PlexResource, fallbackToken: String) async -> URL? {
        let token = resource.accessToken ?? fallbackToken
        let candidates = resource.connections.compactMap { connection -> (Int, URL)? in
            guard let url = URL(string: connection.uri) else { return nil }
            return (connection.priority, url)
        }
        let reachable: [(Int, URL)] = await withTaskGroup(of: (Int, URL)?.self) { group in
            for candidate in candidates {
                group.addTask {
                    await PlexServer.isReachable(candidate.1, token: token) ? candidate : nil
                }
            }
            var results: [(Int, URL)] = []
            for await result in group {
                if let result { results.append(result) }
            }
            return results
        }
        return reachable.min { $0.0 < $1.0 }?.1
    }
}
