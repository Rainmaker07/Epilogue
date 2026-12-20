import Foundation

struct Chapter: Identifiable, Hashable, Sendable {
    let id: Int
    let title: String
    let start: TimeInterval
    let end: TimeInterval
    var duration: TimeInterval { max(0, end - start) }
}
