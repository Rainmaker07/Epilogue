import Foundation

/// Finds where a server can be reached. Shared by the iPhone and the Apple TV apps.
enum PlexFinder {
    enum Found {
        /// The address in use still answers.
        case unchanged
        case moved(PlexServer)
        case nowhere
    }

    /// The address in use first, then the ones added by hand, then the ones plex.tv knows.
    /// The server list is asked for once at most.
    static func find(_ current: PlexServer, saved: [URL], accountToken: String) async -> Found {
        // The relay answers from anywhere, so it counts only when nothing direct does: look again each time.
        let relayed = PlexRelay.isRelay(current.baseURL)
        if !relayed, await PlexServer.isReachable(current.baseURL, token: current.token, timeout: 3) { return .unchanged }
        // Asked while the saved addresses are being tried, so a dead one doesn't add its whole wait.
        async let listed = plexAddress(of: current, accountToken: accountToken)
        if let url = await firstAnswering(saved, machine: current.machineIdentifier) {
            var updated = current
            updated.baseURL = url
            return updated == current ? .unchanged : .moved(updated)
        }
        guard let updated = await listed else {
            if relayed, await PlexServer.isReachable(current.baseURL, token: current.token, timeout: 3) { return .unchanged }
            return .nowhere
        }
        return updated == current ? .unchanged : .moved(updated)
    }

    /// Why an address typed in by hand can't be used, or nil when it's good.
    static func problem(with url: URL, for server: PlexServer) async -> String? {
        guard let found = await PlexServer.identity(url, timeout: 8) else { return "Nothing answered at that address." }
        guard found == server.machineIdentifier else {
            return "A different server answers there. Choose it in the list of servers instead."
        }
        guard await PlexServer.isReachable(url, token: server.token, timeout: 8) else {
            return "The server there didn't accept your account."
        }
        return nil
    }

    /// All at once, with time for a slow VPN to wake up; the one added first wins.
    private static func firstAnswering(_ urls: [URL], machine: String) async -> URL? {
        guard !urls.isEmpty else { return nil }
        return await withTaskGroup(of: (Int, Bool).self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask { (index, await PlexServer.identity(url, timeout: 6) == machine) }
            }
            var answers: [Int: Bool] = [:]
            for await (index, answered) in group {
                answers[index] = answered
                // Settled as soon as everything added before a good one has been heard from.
                for position in urls.indices {
                    guard let answer = answers[position] else { break }
                    if answer {
                        group.cancelAll()
                        return urls[position]
                    }
                }
            }
            return nil
        }
    }

    private static func plexAddress(of current: PlexServer, accountToken: String) async -> PlexServer? {
        guard let resources = try? await PlexTV.servers(token: accountToken),
              let resource = resources.first(where: { $0.clientIdentifier == current.machineIdentifier }),
              let url = await PlexTV.bestConnection(for: resource, fallbackToken: accountToken) else { return nil }
        var updated = current
        updated.baseURL = url
        updated.token = resource.accessToken ?? current.token
        return updated
    }
}
