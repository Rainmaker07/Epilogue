import Foundation

/// Lyrics from lrclib.net, a free community collection, for songs that have none of their own.
/// Off until it's switched on: looking a song up sends its title, artist, album and length there.
enum LRCLIB {
    static let settingKey = "music.lrclib"
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: settingKey) }

    /// One answer from the site.
    struct Record: Decodable {
        var duration: Double?
        var instrumental: Bool?
        var plainLyrics: String?
        var syncedLyrics: String?

        /// The timed lyrics when there are any.
        var text: String? {
            if instrumental == true { return nil }
            for text in [syncedLyrics, plainLyrics] {
                if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
            }
            return nil
        }
    }

    /// The search result that is this recording: the same length (within two seconds), timed lyrics first.
    static func best(of records: [Record], duration: TimeInterval) -> Record? {
        let close = records.filter { record in
            guard let length = record.duration, record.text != nil else { return false }
            return abs(length - duration) <= 2
        }
        return close.first { $0.syncedLyrics?.isEmpty == false } ?? close.first
    }

    static func address(_ path: String, _ values: [(String, String)]) -> URL? {
        // A "+" or "&" in a title has to arrive as itself.
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let query = values.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: plain) ?? "")"
        }
        return URL(string: "https://lrclib.net/api/\(path)?" + query.joined(separator: "&"))
    }

    /// The saved copy, or what the site has. `name` is what it's saved under.
    static func text(
        name: String, title: String, artist: String, album: String, duration: TimeInterval
    ) async -> String? {
        let file = folder.appendingPathComponent(name.replacingOccurrences(of: ":", with: "_") + ".lrc")
        if let saved = try? String(contentsOf: file, encoding: .utf8) { return saved }
        guard !title.isEmpty, !artist.isEmpty, artist != "Unknown Artist" else { return nil }

        var found: String?
        if !album.isEmpty, duration > 0,
           let url = address("get", [
               ("track_name", title), ("artist_name", artist), ("album_name", album),
               ("duration", String(Int(duration.rounded()))),
           ]),
           let record: Record = await fetch(url) {
            found = record.text
        }
        // The album is often named differently (compilations, remasters): search without it.
        if found == nil, let url = address("search", [("track_name", title), ("artist_name", artist)]),
           let records: [Record] = await fetch(url) {
            found = best(of: records, duration: duration)?.text
        }
        if let found { try? found.write(to: file, atomically: true, encoding: .utf8) }
        return found
    }

    private static var folder: URL {
        let url = AppFiles.directory.appendingPathComponent("Lyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func fetch<T: Decodable>(_ url: URL) async -> T? {
        var request = URLRequest(url: url, timeoutInterval: 15)
        // The site asks apps to say who they are.
        request.setValue("Epilogue/\(PlexIdentity.version)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
