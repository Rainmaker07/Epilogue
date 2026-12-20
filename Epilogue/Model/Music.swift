import Foundation

enum AppMode: String {
    case audiobooks, music
}

enum RepeatMode: String {
    case off, all, one

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

enum MusicRoute: Hashable {
    case album(String)
    case artist(String)
    case playlist(String)
}

/// A song as the music player sees it.
struct MusicTrack: Identifiable, Hashable, Codable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let albumID: String?
    let artistID: String?
    let thumb: String?
    let duration: TimeInterval
    let partKey: String?
    let container: String?
    let file: String?
    let gain: Double?
    let lyricsKey: String?
    let rating: Double?
    let discNumber: Int?
    let trackNumber: Int?
    let playlistItemID: String?

    init(_ m: PlexMetadata) {
        id = m.ratingKey
        title = m.title
        artist = m.originalTitle?.nonEmpty ?? m.grandparentTitle ?? "Unknown Artist"
        album = m.parentTitle ?? ""
        albumID = m.parentRatingKey
        artistID = m.grandparentRatingKey
        thumb = m.parentThumb ?? m.thumb ?? m.grandparentThumb
        duration = m.seconds
        partKey = m.part?.key
        container = m.part?.container ?? m.media.first?.container
        file = m.part?.file
        let audio = m.part?.streams.first { $0.streamType == 2 }
        gain = audio?.gain ?? audio?.albumGain
        lyricsKey = m.part?.streams.first { $0.streamType == 4 }?.key
        rating = m.userRating
        discNumber = m.parentIndex
        trackNumber = m.index
        playlistItemID = m.playlistItemID
    }
}

struct QueueEntry: Identifiable, Hashable {
    let id = UUID()
    var track: MusicTrack
}

struct LyricLine: Hashable {
    let time: TimeInterval?
    let text: String
}

struct Lyrics: Hashable {
    let lines: [LyricLine]

    var isSynced: Bool { lines.contains { $0.time != nil } }

    /// Reads plain text or LRC (`[mm:ss.xx] line`) lyrics.
    static func parse(_ raw: String) -> Lyrics? {
        var lines: [LyricLine] = []
        for rawLine in raw.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            var times: [TimeInterval] = []
            while line.hasPrefix("["), let close = line.firstIndex(of: "]") {
                let tag = line[line.index(after: line.startIndex)..<close]
                let parts = tag.split(separator: ":")
                if parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]) {
                    times.append(minutes * 60 + seconds)
                    line = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
                } else if tag.contains(":") {
                    line = ""   // metadata tag such as [ar:Artist]
                    break
                } else {
                    break
                }
            }
            if times.isEmpty {
                lines.append(LyricLine(time: nil, text: line))
            } else {
                for time in times { lines.append(LyricLine(time: time, text: line)) }
            }
        }
        let synced = lines.contains { $0.time != nil }
        if synced { lines = lines.filter { $0.time != nil }.sorted { ($0.time ?? 0) < ($1.time ?? 0) } }
        guard lines.contains(where: { !$0.text.isEmpty }) else { return nil }
        return Lyrics(lines: lines)
    }
}


/// The play queue as shared between devices (a window around the current song keeps it small).
struct MusicQueueSnapshot: Codable {
    var updated: Date
    var device: String
    var tracks: [MusicTrack]
    var index: Int
    var position: TimeInterval
    var shuffle: Bool
    var repeatMode: String
    var playing: Bool
}
