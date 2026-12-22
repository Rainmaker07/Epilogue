#if os(watchOS)
import Foundation
import Security
import WidgetKit

/// The book shown on the watch face, handed from the watch app to its widgets.
/// Goes through a keychain group both targets share: unlike an App Group it needs no registration with Apple.
enum WatchFace {
    static func load() -> WatchBook? {
        read("book").flatMap { WatchCoder.decode(WatchBook.self, $0) }
    }

    static func save(_ book: WatchBook) {
        guard book != load(), let data = WatchCoder.encode(book) else { return }
        write(data, "book")
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func saveCover(_ data: Data, path: String) {
        guard read("coverPath") != Data(path.utf8) else { return }
        write(data, "cover")
        write(Data(path.utf8), "coverPath")
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// The saved cover, if it belongs to this book.
    static func cover(for book: WatchBook?) -> Data? {
        guard let path = book?.cover, read("coverPath") == Data(path.utf8) else { return nil }
        return read("cover")
    }

    // MARK: Storage

    // No access group is named here: the shared one is the first (and only) in both targets' entitlements, so it's the default.
    private static func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "watch-face", kSecAttrAccount: name]
    }

    private static func read(_ name: String) -> Data? {
        var request = query(name)
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private static func write(_ data: Data, _ name: String) {
        let update = [kSecValueData: data] as CFDictionary
        guard SecItemUpdate(query(name) as CFDictionary, update) == errSecItemNotFound else { return }
        var item = query(name)
        item[kSecValueData] = data
        // The watch face also updates while the watch is locked on its charger.
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }
}
#endif
