import Foundation

// Books that are kept on the watch itself, so they play without the iPhone.

struct WatchDownload: Codable, Hashable, Identifiable {
    struct File: Codable, Hashable {
        var id: String
        /// Where to get it on the Plex server. Emptied once it's here.
        var url: String
        var name: String
        var duration: TimeInterval
        var isHere = false
    }

    var id: String
    /// The Plex server it's from.
    var machine: String
    var title: String
    var author: String
    var cover: String?
    var duration: TimeInterval
    var position: TimeInterval
    var positionDate: Date
    var files: [File]
    var chapters: [WatchChapter]
    var skipBack: Int
    var skipForward: Int
    var rate: Double

    var isComplete: Bool { files.allSatisfy(\.isHere) }
    var fraction: Double { duration > 0 ? min(1, max(0, position / duration)) : 0 }

    /// The file that holds a spot in the book, and the spot in that file.
    func file(at position: TimeInterval) -> (index: Int, time: TimeInterval) {
        var start: TimeInterval = 0
        for (index, file) in files.enumerated() {
            if position < start + file.duration || index == files.count - 1 { return (index, max(0, position - start)) }
            start += file.duration
        }
        return (0, 0)
    }

    func start(ofFile index: Int) -> TimeInterval { files.prefix(index).reduce(0) { $0 + $1.duration } }

    func chapter(at position: TimeInterval) -> Int? { chapters.lastIndex { $0.start <= position + 0.5 } }
}

/// What was listened to on the watch alone; the phone passes it on to Plex.
struct WatchListening: Codable, Hashable {
    var machine: String
    var bookID: String
    var position: TimeInterval
    var duration: TimeInterval
    var finished: Bool
    var date: Date
    /// Listened since the last report.
    var seconds: TimeInterval
    var fileID: String
    var fileTime: TimeInterval
    var fileDuration: TimeInterval
}

struct WatchPosition: Codable, Hashable {
    var position: TimeInterval
    var date: Date
}
