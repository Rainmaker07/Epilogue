import Foundation

struct Chapter: Identifiable, Hashable, Sendable {
    let id: Int
    let title: String
    let start: TimeInterval
    let end: TimeInterval
    var duration: TimeInterval { max(0, end - start) }
}

extension Array where Element == Chapter {
    /// Keeps chapters inside the book: a file's last chapter often has no end time of its own.
    func clamped(to duration: TimeInterval) -> [Chapter] {
        guard duration > 0 else { return self }
        return filter { $0.start < duration }
            .map { Chapter(id: $0.id, title: $0.title, start: $0.start, end: Swift.min($0.end, duration)) }
    }
}
