import Foundation

/// Identifies this app to Plex. Plex requires these headers on every request.
enum PlexIdentity {
    static let product = "Epilogue"

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
    }

    static let clientIdentifier: String = {
        let key = "plex.clientIdentifier"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let created = UUID().uuidString
        UserDefaults.standard.set(created, forKey: key)
        return created
    }()

    #if os(tvOS)
    static let platform = "tvOS"
    static let device = "Apple TV"
    #else
    static let platform = "iOS"
    static let device = isPad ? "iPad" : "iPhone"

    private static var isPad: Bool {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        var machine = [CChar](repeating: 0, count: max(1, size))
        sysctlbyname("hw.machine", &machine, &size, nil, 0)
        return String(cString: machine).hasPrefix("iPad")
    }
    #endif

    static var headers: [String: String] {
        [
            "Accept": "application/json",
            "X-Plex-Product": product,
            "X-Plex-Version": version,
            "X-Plex-Client-Identifier": clientIdentifier,
            "X-Plex-Platform": platform,
            "X-Plex-Device": device,
            "X-Plex-Device-Name": product,
            "X-Plex-Provides": "player",
        ]
    }
}

enum PlexError: LocalizedError {
    case http(Int)
    case invalidResponse
    case noReachableConnection
    case notSignedIn

    var errorDescription: String? {
        switch self {
        case .http(401):
            return "Plex rejected the sign-in (401). Try signing in again."
        case .http(let code):
            return "The Plex server answered with HTTP \(code)."
        case .invalidResponse:
            return "Unexpected response from Plex."
        case .noReachableConnection:
            return "Couldn't reach this server. Check that it's online and that Plex Remote Access (or a VPN like Tailscale) is working."
        case .notSignedIn:
            return "You're not signed in to Plex."
        }
    }
}

enum PlexHTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: 300 << 20)
        config.requestCachePolicy = .useProtocolCachePolicy
        return URLSession(configuration: config)
    }()

    static func request(
        _ url: URL,
        method: String = "GET",
        token: String? = nil,
        body: Data? = nil,
        contentType: String? = nil,
        timeout: TimeInterval = 20
    ) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        for (key, value) in PlexIdentity.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let token { request.setValue(token, forHTTPHeaderField: "X-Plex-Token") }
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        request.httpBody = body
        return request
    }

    @discardableResult
    static func send(_ request: URLRequest) async throws -> Data {
        // Fail fast instead of waiting out a timeout when the device has no connection at all.
        if !NetworkMonitor.isOnlineNow { throw URLError(.notConnectedToInternet) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw PlexError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw PlexError.http(http.statusCode) }
        return data
    }

    /// Headers for media requests made by AVPlayer, so Plex sees a normal, identified client.
    static var mediaHeaders: [String: String] {
        var headers = PlexIdentity.headers
        headers["Accept"] = nil
        return headers
    }

    /// Asks the server for the first bytes of a stream and says what came back (used to explain a stuck player).
    static func probe(_ url: URL) async -> String {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        for (key, value) in mediaHeaders { request.setValue(value, forHTTPHeaderField: key) }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return "no HTTP response" }
            let type = http.value(forHTTPHeaderField: "Content-Type") ?? "unknown type"
            return "HTTP \(http.statusCode), \(type), \(data.count) bytes received, range support: \(http.statusCode == 206 ? "yes" : "no")"
        } catch {
            return "request failed: \(error.localizedDescription)"
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, _ request: URLRequest) async throws -> T {
        let data = try await send(request)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    /// Strict percent-encoding for query keys and values (also encodes `+`, `&`, `=`, `[`, `]`).
    static func encode(_ string: String) -> String {
        string.addingPercentEncoding(withAllowedCharacters: unreserved) ?? string
    }

    static func query(_ items: [(String, String)]) -> String {
        items.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
    }
}
