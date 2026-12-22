#if os(watchOS)
import Foundation
import WidgetKit

/// The book shown on the watch face, handed from the watch app to its widgets through the App Group.
enum WatchFace {
    private static var groupID: String {
        var id = Bundle.main.bundleIdentifier ?? ""
        for suffix in [".widgets", ".watchkitapp"] where id.hasSuffix(suffix) { id = String(id.dropLast(suffix.count)) }
        return "group.\(id)"
    }

    private static var defaults: UserDefaults? { UserDefaults(suiteName: groupID) }

    static func load() -> WatchBook? {
        defaults?.data(forKey: "book").flatMap { WatchCoder.decode(WatchBook.self, $0) }
    }

    static func save(_ book: WatchBook) {
        guard book != load(), let data = WatchCoder.encode(book) else { return }
        defaults?.set(data, forKey: "book")
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func saveCover(_ data: Data, path: String) {
        guard defaults?.string(forKey: "coverPath") != path else { return }
        defaults?.set(data, forKey: "cover")
        defaults?.set(path, forKey: "coverPath")
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// The saved cover, if it belongs to this book.
    static func cover(for book: WatchBook?) -> Data? {
        guard let path = book?.cover, defaults?.string(forKey: "coverPath") == path else { return nil }
        return defaults?.data(forKey: "cover")
    }
}
#endif
