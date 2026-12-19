import ActivityKit
import Foundation
import UIKit

// Code in this folder is compiled into both the app and the widget extension.

struct WidgetBook: Codable, Hashable, Identifiable {
    let id: String
    let title: String
    let author: String
    let fraction: Double
    let remaining: String?
    let cover: String?
}

struct WidgetSnapshot: Codable {
    var books: [WidgetBook]
    var updated: Date

    static let placeholder = WidgetSnapshot(
        books: [WidgetBook(id: "0", title: "Your Next Book", author: "Epilogue", fraction: 0.4, remaining: "3h 20m left", cover: nil)],
        updated: Date()
    )
}

/// State of the sleep-timer Live Activity.
struct PlaybackActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var chapter: String
        var isPlaying: Bool
        var sleepEnd: Date
        var progressStart: Date?
        var progressEnd: Date?
        var fraction: Double
    }

    var bookTitle: String
    var author: String
    var coverName: String?
}

/// Files shared between the app and its widgets through the App Group container.
enum SharedStorage {
    static var appBundleID: String {
        let id = Bundle.main.bundleIdentifier ?? "app.epilogue.player"
        return id.hasSuffix(".widgets") ? String(id.dropLast(".widgets".count)) : id
    }

    static var groupID: String { "group.\(appBundleID)" }

    static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)
    }

    private static func file(_ name: String) -> URL? { container?.appendingPathComponent(name) }

    static func saveSnapshot(_ snapshot: WidgetSnapshot) {
        guard let url = file("widget-snapshot.json"), let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func loadSnapshot() -> WidgetSnapshot? {
        guard let url = file("widget-snapshot.json"), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    static func coverExists(_ name: String, maxAge: TimeInterval = 86_400) -> Bool {
        guard let url = file(name),
              let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        else { return false }
        return Date().timeIntervalSince(date) < maxAge
    }

    /// Saves a small JPEG copy of a cover (widgets and Live Activities have tight memory limits).
    static func saveCover(_ image: UIImage, name: String, maxSide: CGFloat = 300) {
        guard let url = file(name) else { return }
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        try? small.jpegData(compressionQuality: 0.8)?.write(to: url, options: .atomic)
    }

    static func cover(named name: String?) -> UIImage? {
        guard let name, let url = file(name), let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }
}
