import Foundation

/// Collects field changes for Plex's metadata edit endpoint.
struct PlexEdit {
    private(set) var fields: [(String, String)] = []
    var isEmpty: Bool { fields.isEmpty }

    /// Sets a plain field (e.g. `title`, `summary`, `studio`) and locks it so Plex agents don't overwrite it.
    mutating func set(_ field: String, _ value: String, lock: Bool = true) {
        fields.append(("\(field).value", value))
        if lock { fields.append(("\(field).locked", "1")) }
    }

    /// Replaces a tag list (e.g. `genre`, `collection`, `mood`).
    mutating func setTags(_ field: String, new: [String], old: [String]) {
        for (index, tag) in new.enumerated() {
            fields.append(("\(field)[\(index)].tag.tag", tag))
        }
        let removed = old.filter { !new.contains($0) }
        if !removed.isEmpty {
            fields.append(("\(field)[].tag.tag-", removed.map { $0.replacingOccurrences(of: ",", with: "%2C") }.joined(separator: ",")))
        }
        fields.append(("\(field).locked", "1"))
    }
}

/// A connected Plex Media Server.
struct PlexServer: Hashable, Codable, Sendable {
    var name: String
    var machineIdentifier: String
    var baseURL: URL
    var token: String

    enum MetadataType: Int {
        case artist = 8
        case album = 9
        case track = 10
    }

    // MARK: URLs

    func url(_ path: String, _ query: [(String, String)] = []) -> URL {
        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        let separator = path.contains("?") ? "&" : "?"
        let string = base + path + separator + PlexHTTP.query(query + [("X-Plex-Token", token)])
        return URL(string: string) ?? baseURL
    }

    /// Image sizes are rounded to a few buckets so each picture is downloaded and cached only a few times.
    static func imageBucket(_ size: Int) -> Int { size <= 256 ? 256 : (size <= 512 ? 512 : 1024) }

    func imageURL(_ path: String?, size: Int) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        let bucket = Self.imageBucket(size)
        return url("/photo/:/transcode", [
            ("width", "\(bucket)"), ("height", "\(bucket)"),
            ("minSize", "1"), ("upscale", "1"), ("url", path),
        ])
    }

    /// Direct (untranscoded) stream of a media part. Plex supports HTTP range requests here.
    func streamURL(partKey: String) -> URL {
        url(partKey)
    }

    // MARK: Requests

    func get<T: Decodable>(_ path: String, _ query: [(String, String)] = []) async throws -> T {
        try await PlexHTTP.decode(T.self, PlexHTTP.request(url(path, query), token: token))
    }

    func rawGet(_ path: String, _ query: [(String, String)] = []) async throws -> Data {
        try await PlexHTTP.send(PlexHTTP.request(url(path, query), token: token))
    }

    func send(_ method: String, _ path: String, _ query: [(String, String)] = [], body: Data? = nil, contentType: String? = nil) async throws {
        var request = PlexHTTP.request(url(path, query), method: method, token: token, body: body, contentType: contentType, timeout: 60)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        try await PlexHTTP.send(request)
    }

    /// Turns what someone typed ("192.168.1.20", "nas.local:32400", "https://plex.example.com") into a server address.
    static func address(from text: String) -> URL? {
        var string = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !string.isEmpty, !string.contains(" ") else { return nil }
        let typedScheme = string.contains("://")
        if !typedScheme { string = "http://" + string }
        guard var parts = URLComponents(string: string), let host = parts.host, !host.isEmpty,
              parts.scheme == "http" || parts.scheme == "https" else { return nil }
        // A bare address means Plex's own port; a typed https address is usually a proxy on the standard one.
        if parts.port == nil, parts.scheme == "http" { parts.port = 32400 }
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }

    /// Which server answers at an address. Asked without the token, so it isn't handed to a stranger.
    static func identity(_ baseURL: URL, timeout: TimeInterval = 5) async -> String? {
        struct Identity: Decodable { let machineIdentifier: String }
        var request = PlexHTTP.request(baseURL.appendingPathComponent("identity"), timeout: timeout)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return (try? await PlexHTTP.decode(PlexContainer<Identity>.self, request))?.mediaContainer.machineIdentifier
    }

    static func isReachable(_ baseURL: URL, token: String, timeout: TimeInterval = 5) async -> Bool {
        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/identity") else { return false }
        var request = PlexHTTP.request(url, token: token, timeout: timeout)
        request.cachePolicy = .reloadIgnoringLocalCacheData      // a saved answer says nothing about the server right now
        return (try? await PlexHTTP.send(request)) != nil
    }

    // MARK: Library

    func sections() async throws -> [PlexDirectory] {
        let container: PlexContainer<PlexDirectoryList> = try await get("/library/sections")
        return container.mediaContainer.directories
    }

    func metadata(_ id: String, includeChapters: Bool = false) async throws -> PlexMetadata? {
        var query: [(String, String)] = []
        if includeChapters { query.append(("includeChapters", "1")) }
        let container: PlexContainer<PlexMetadataList> = try await get("/library/metadata/\(id)", query)
        return container.mediaContainer.metadata.first
    }

    func children(_ id: String) async throws -> [PlexMetadata] {
        let container: PlexContainer<PlexMetadataList> = try await get("/library/metadata/\(id)/children")
        return container.mediaContainer.metadata
    }

    // MARK: Playback state

    /// Reports playback position. Requires "Store track progress" on the library (the Prologue setup).
    func timeline(ratingKey: String, state: String, time: TimeInterval, duration: TimeInterval) async throws {
        try await send("GET", "/:/timeline", [
            ("ratingKey", ratingKey),
            ("key", "/library/metadata/\(ratingKey)"),
            ("state", state),
            ("time", "\(Int(time * 1000))"),
            ("duration", "\(Int(duration * 1000))"),
        ])
    }

    func scrobble(_ id: String) async throws {
        try await send("GET", "/:/scrobble", [("key", id), ("identifier", "com.plexapp.plugins.library")])
    }

    func unscrobble(_ id: String) async throws {
        try await send("GET", "/:/unscrobble", [("key", id), ("identifier", "com.plexapp.plugins.library")])
    }

    // MARK: Editing

    func edit(section: String, type: MetadataType, id: String, _ edit: PlexEdit) async throws {
        guard !edit.isEmpty else { return }
        let query = [("type", "\(type.rawValue)"), ("id", id), ("includeExternalMedia", "1")] + edit.fields
        try await send("PUT", "/library/sections/\(section)/all", query)
    }

    /// Uploads a new poster (cover / author photo) and makes it the selected one.
    func uploadPoster(id: String, imageData: Data) async throws {
        try await send("POST", "/library/metadata/\(id)/posters", body: imageData, contentType: "image/jpeg")
    }
}
