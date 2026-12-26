import Foundation

// What the iPhone and the Apple Watch say to each other. Compiled into both apps and the watch face widgets.

struct WatchBook: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var author: String
    /// 0...1
    var fraction: Double
    /// "3h 20m left"
    var remaining: String?
    var cover: String?
}

struct WatchChapter: Codable, Hashable {
    var title: String
    var start: TimeInterval
    var end: TimeInterval
}

/// What the phone is playing, or has loaded and paused.
struct WatchNow: Codable, Hashable {
    var isMusic = false
    var id: String
    /// Chapter or song.
    var title: String
    /// Book (or author), or artist.
    var subtitle: String
    var cover: String?
    var isPlaying = false
    /// False while buffering, so the watch's clock waits too.
    var isAdvancing = false
    var rate: Double = 1
    var position: TimeInterval
    /// When `position` was true.
    var asOf = Date()
    /// The current chapter (or song) on the same timeline as `position`.
    var start: TimeInterval
    var end: TimeInterval
    var chapters: [WatchChapter] = []
    var chapterIndex: Int?
    var sleepDeadline: Date?
    var sleepsAtChapterEnd = false
    var isFavourite = false
    var isShuffled = false
    var skipBack = 15
    var skipForward = 30

    /// The phone only sends changes; in between the watch works out the position itself.
    func position(at date: Date) -> TimeInterval {
        guard isAdvancing else { return position }
        return min(max(end, position), position + max(0, date.timeIntervalSince(asOf)) * rate)
    }
}

struct WatchState: Codable, Hashable {
    var isSignedIn = true
    var recents: [WatchBook] = []
    var now: WatchNow?

    /// Whether the other side would notice the difference (a steadily moving position is not one).
    func isEquivalent(to other: WatchState, at date: Date = Date()) -> Bool {
        var a = self, b = other
        if let x = now, let y = other.now, abs(x.position(at: date) - y.position(at: date)) > 2 { return false }
        a.now?.position = 0; b.now?.position = 0
        a.now?.asOf = .distantPast; b.now?.asOf = .distantPast
        return a == b
    }
}

enum WatchCommand: Codable {
    case refresh
    case play, pause
    case skipBack, skipForward
    case previous, next
    case start(bookID: String)
    case chapter(Int)
    case sleep(minutes: Int)
    case sleepAtChapterEnd
    case sleepExtend
    case sleepOff
    case bookmark
    case speed(Double)
    case favourite(Bool)
    case shuffle
    case cover(String)
    /// Everything the watch needs to get a book from the Plex server and keep it.
    case download(bookID: String)
    case position(bookID: String)
}

struct WatchReply: Codable {
    var state: WatchState?
    var cover: Data?
    var error: String?
    var download: WatchDownload?
    var position: WatchPosition?
}

enum WatchCoder {
    static func encode<T: Encodable>(_ value: T) -> Data? {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try? encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) -> T? {
        try? PropertyListDecoder().decode(type, from: data)
    }
}
