import Foundation

// MARK: - Lossy decoding helpers (Plex mixes strings and numbers between versions)

extension KeyedDecodingContainer {
    func lossyInt(_ key: Key) -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return Int(exactly: value.rounded(.towardZero)) }
        if let value = try? decodeIfPresent(String.self, forKey: key) { return Int(value) }
        return nil
    }

    func lossyString(_ key: Key) -> String? {
        if let value = try? decodeIfPresent(String.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return String(value) }
        return nil
    }

    func lossyDouble(_ key: Key) -> Double? {
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(String.self, forKey: key) { return Double(value) }
        return nil
    }

    func lossyBool(_ key: Key) -> Bool? {
        if let value = try? decodeIfPresent(Bool.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return value != 0 }
        if let value = try? decodeIfPresent(String.self, forKey: key) { return value == "1" || value == "true" }
        return nil
    }

    func array<T: Decodable>(_ type: T.Type, _ key: Key) -> [T] {
        (try? decodeIfPresent([T].self, forKey: key)) ?? []
    }
}

// MARK: - Containers

struct PlexContainer<Content: Decodable>: Decodable {
    let mediaContainer: Content
    enum CodingKeys: String, CodingKey { case mediaContainer = "MediaContainer" }
}

struct PlexDirectoryList: Decodable {
    let directories: [PlexDirectory]
    enum CodingKeys: String, CodingKey { case directories = "Directory" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        directories = c.array(PlexDirectory.self, .directories)
    }
}

struct PlexMetadataList: Decodable {
    let metadata: [PlexMetadata]
    let totalSize: Int?
    enum CodingKeys: String, CodingKey { case metadata = "Metadata", totalSize }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        metadata = c.array(PlexMetadata.self, .metadata)
        totalSize = c.lossyInt(.totalSize)
    }
}

struct PlexHub: Decodable {
    let type: String?
    let metadata: [PlexMetadata]
    enum CodingKeys: String, CodingKey { case type, metadata = "Metadata" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.lossyString(.type)
        metadata = c.array(PlexMetadata.self, .metadata)
    }
}

struct PlexHubList: Decodable {
    let hubs: [PlexHub]
    enum CodingKeys: String, CodingKey { case hubs = "Hub" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hubs = c.array(PlexHub.self, .hubs)
    }
}

/// A library section (we only care about music sections, `type == "artist"`).
struct PlexDirectory: Decodable, Identifiable, Hashable {
    let key: String
    let title: String
    let type: String?
    var id: String { key }

    enum CodingKeys: String, CodingKey { case key, title, type }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.lossyString(.key) ?? ""
        title = c.lossyString(.title) ?? "Library"
        type = c.lossyString(.type)
    }
}

struct PlexTag: Decodable, Hashable {
    let tag: String
}

/// An audio, video or lyrics stream inside a file. Loudness values come from Plex's audio analysis.
struct PlexStream: Decodable, Hashable {
    let id: String?
    let streamType: Int?
    let key: String?
    let format: String?
    let gain: Double?
    let albumGain: Double?

    enum CodingKeys: String, CodingKey { case id, streamType, key, format, gain, albumGain }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lossyString(.id)
        streamType = c.lossyInt(.streamType)
        key = c.lossyString(.key)
        format = c.lossyString(.format)
        gain = c.lossyDouble(.gain)
        albumGain = c.lossyDouble(.albumGain)
    }
}

struct PlexPart: Decodable, Hashable {
    let key: String
    let duration: Int?
    let file: String?
    let size: Int?
    let container: String?
    let streams: [PlexStream]

    enum CodingKeys: String, CodingKey { case key, duration, file, size, container, streams = "Stream" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.lossyString(.key) ?? ""
        duration = c.lossyInt(.duration)
        file = c.lossyString(.file)
        size = c.lossyInt(.size)
        container = c.lossyString(.container)
        streams = c.array(PlexStream.self, .streams)
    }
}

struct PlexMedia: Decodable, Hashable {
    let duration: Int?
    let container: String?
    let parts: [PlexPart]

    enum CodingKeys: String, CodingKey { case duration, container, parts = "Part" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        duration = c.lossyInt(.duration)
        container = c.lossyString(.container)
        parts = c.array(PlexPart.self, .parts)
    }
}

struct PlexChapter: Decodable, Hashable {
    let tag: String?
    let index: Int?
    let startTimeOffset: Int?
    let endTimeOffset: Int?

    enum CodingKeys: String, CodingKey { case tag, index, startTimeOffset, endTimeOffset }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tag = c.lossyString(.tag)
        index = c.lossyInt(.index)
        startTimeOffset = c.lossyInt(.startTimeOffset)
        endTimeOffset = c.lossyInt(.endTimeOffset)
    }
}

/// Generic Plex metadata item: artist (author), album (book) or track (file/chapter).
struct PlexMetadata: Decodable, Identifiable, Hashable {
    let ratingKey: String
    let type: String?
    let title: String
    let titleSort: String?
    let originalTitle: String?
    let parentTitle: String?
    let parentRatingKey: String?
    let grandparentTitle: String?
    let summary: String?
    let thumb: String?
    let art: String?
    let year: Int?
    let originallyAvailableAt: String?
    let studio: String?
    let index: Int?
    let parentIndex: Int?
    let duration: Int?
    let viewOffset: Int?
    let viewCount: Int?
    let lastViewedAt: Int?
    let addedAt: Int?
    let updatedAt: Int?
    let leafCount: Int?
    let viewedLeafCount: Int?
    let librarySectionID: String?
    let userRating: Double?
    let grandparentRatingKey: String?
    let grandparentThumb: String?
    let parentThumb: String?
    let playlistItemID: String?
    let smart: Bool?
    let composite: String?
    let genres: [PlexTag]
    let collections: [PlexTag]
    let moods: [PlexTag]
    let styles: [PlexTag]
    let media: [PlexMedia]
    let chapters: [PlexChapter]

    var id: String { ratingKey }

    enum CodingKeys: String, CodingKey {
        case ratingKey, type, title, titleSort, originalTitle, parentTitle, parentRatingKey
        case grandparentTitle, summary, thumb, art, year, originallyAvailableAt, studio
        case index, parentIndex, duration, viewOffset, viewCount, lastViewedAt, addedAt
        case updatedAt, leafCount, viewedLeafCount, librarySectionID
        case userRating, grandparentRatingKey, grandparentThumb, parentThumb, playlistItemID, smart, composite
        case genres = "Genre", collections = "Collection", moods = "Mood", styles = "Style"
        case media = "Media", chapters = "Chapter"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ratingKey = c.lossyString(.ratingKey) ?? UUID().uuidString
        type = c.lossyString(.type)
        title = c.lossyString(.title) ?? ""
        titleSort = c.lossyString(.titleSort)
        originalTitle = c.lossyString(.originalTitle)
        parentTitle = c.lossyString(.parentTitle)
        parentRatingKey = c.lossyString(.parentRatingKey)
        grandparentTitle = c.lossyString(.grandparentTitle)
        summary = c.lossyString(.summary)
        thumb = c.lossyString(.thumb)
        art = c.lossyString(.art)
        year = c.lossyInt(.year)
        originallyAvailableAt = c.lossyString(.originallyAvailableAt)
        studio = c.lossyString(.studio)
        index = c.lossyInt(.index)
        parentIndex = c.lossyInt(.parentIndex)
        duration = c.lossyInt(.duration)
        viewOffset = c.lossyInt(.viewOffset)
        viewCount = c.lossyInt(.viewCount)
        lastViewedAt = c.lossyInt(.lastViewedAt)
        addedAt = c.lossyInt(.addedAt)
        updatedAt = c.lossyInt(.updatedAt)
        leafCount = c.lossyInt(.leafCount)
        viewedLeafCount = c.lossyInt(.viewedLeafCount)
        librarySectionID = c.lossyString(.librarySectionID)
        userRating = c.lossyDouble(.userRating)
        grandparentRatingKey = c.lossyString(.grandparentRatingKey)
        grandparentThumb = c.lossyString(.grandparentThumb)
        parentThumb = c.lossyString(.parentThumb)
        playlistItemID = c.lossyString(.playlistItemID)
        smart = c.lossyBool(.smart)
        composite = c.lossyString(.composite)
        genres = c.array(PlexTag.self, .genres)
        collections = c.array(PlexTag.self, .collections)
        moods = c.array(PlexTag.self, .moods)
        styles = c.array(PlexTag.self, .styles)
        media = c.array(PlexMedia.self, .media)
        chapters = c.array(PlexChapter.self, .chapters)
    }

    /// The first playable file of this item.
    var part: PlexPart? { media.first?.parts.first }

    /// Duration in seconds, falling back to media/part durations.
    var seconds: TimeInterval {
        Double(duration ?? media.first?.duration ?? part?.duration ?? 0) / 1000
    }
}

// MARK: - plex.tv account models

struct PlexPin: Decodable {
    let id: Int
    let code: String
    let authToken: String?
}

struct PlexUser: Decodable, Hashable {
    let username: String?
    let title: String?
    let thumb: String?

    var displayName: String { title ?? username ?? "Plex user" }
}

struct PlexConnection: Decodable, Hashable {
    let uri: String
    let local: Bool
    let relay: Bool

    enum CodingKeys: String, CodingKey { case uri, local, relay }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uri = c.lossyString(.uri) ?? ""
        local = c.lossyBool(.local) ?? false
        relay = c.lossyBool(.relay) ?? false
    }

    /// Lower is better: local direct, then remote direct, then Plex relay.
    var priority: Int { relay ? 2 : (local ? 0 : 1) }
}

/// Which addresses are Plex's relay: the slow way round, used when a server can't be reached directly.
enum PlexRelay {
    private static let key = "plex.relayAddresses"
    static let notice = "You're connected through Plex Relay, which is slow (about 1 Mbps without Plex Pass), because your server can't be reached directly."

    private static func address(_ url: URL) -> String { "\(url.host ?? ""):\(url.port ?? 0)" }

    /// Notes the relay addresses in Plex's list of servers.
    static func remember(_ connections: [PlexConnection], defaults: UserDefaults = .standard) {
        var known = defaults.stringArray(forKey: key) ?? []
        for connection in connections where connection.relay {
            guard let url = URL(string: connection.uri), !known.contains(address(url)) else { continue }
            known.append(address(url))
        }
        // Relay addresses change over time; the recent ones are enough.
        defaults.set(Array(known.suffix(40)), forKey: key)
    }

    static func isRelay(_ url: URL?, defaults: UserDefaults = .standard) -> Bool {
        guard let url else { return false }
        return defaults.stringArray(forKey: key)?.contains(address(url)) ?? false
    }
}

struct PlexResource: Decodable, Identifiable, Hashable {
    let name: String
    let product: String?
    let provides: String?
    let clientIdentifier: String
    let accessToken: String?
    let owned: Bool
    let presence: Bool
    let connections: [PlexConnection]

    var id: String { clientIdentifier }
    var isServer: Bool { (provides ?? "").contains("server") }

    enum CodingKeys: String, CodingKey {
        case name, product, provides, clientIdentifier, accessToken, owned, presence, connections
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lossyString(.name) ?? "Plex Media Server"
        product = c.lossyString(.product)
        provides = c.lossyString(.provides)
        clientIdentifier = c.lossyString(.clientIdentifier) ?? ""
        accessToken = c.lossyString(.accessToken)
        owned = c.lossyBool(.owned) ?? false
        presence = c.lossyBool(.presence) ?? false
        connections = c.array(PlexConnection.self, .connections)
    }
}
