import Foundation
import Observation

/// Metadata that Plex has no field for. Stored by Epilogue, keyed per server + book.
struct BookOverlay: Codable, Hashable {
    var subtitle: String?
    var authorOverride: String?
    var narrators: [String] = []
    var series: String?
    var seriesIndex: String?
    var tags: [String] = []
    var language: String?
    var notes: String?

    init() {}

    enum CodingKeys: String, CodingKey {
        case subtitle, authorOverride, narrators, series, seriesIndex, tags, language, notes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        authorOverride = try c.decodeIfPresent(String.self, forKey: .authorOverride)
        narrators = try c.decodeIfPresent([String].self, forKey: .narrators) ?? []
        series = try c.decodeIfPresent(String.self, forKey: .series)
        seriesIndex = try c.decodeIfPresent(String.self, forKey: .seriesIndex)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        language = try c.decodeIfPresent(String.self, forKey: .language)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
    }

    var isEmpty: Bool {
        subtitle?.nonEmpty == nil && authorOverride?.nonEmpty == nil && narrators.isEmpty
            && series?.nonEmpty == nil && seriesIndex?.nonEmpty == nil && tags.isEmpty
            && language?.nonEmpty == nil && notes?.nonEmpty == nil
    }
}

struct ProgressRecord: Codable, Hashable {
    var position: TimeInterval
    var duration: TimeInterval
    var updatedAt: Date
    var finished: Bool = false

    var fraction: Double { duration > 0 ? min(1, max(0, position / duration)) : 0 }
}

enum AppFiles {
    static var directory: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Epilogue", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ value: T, to name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }
}

@MainActor @Observable
final class OverlayStore {
    private(set) var overlays: [String: BookOverlay]

    init() {
        overlays = AppFiles.load([String: BookOverlay].self, from: "overlays.json") ?? [:]
    }

    func overlay(for key: String) -> BookOverlay {
        overlays[key] ?? BookOverlay()
    }

    func set(_ overlay: BookOverlay, for key: String) {
        overlays[key] = overlay.isEmpty ? nil : overlay
        AppFiles.save(overlays, to: "overlays.json")
    }
}

@MainActor @Observable
final class ProgressStore {
    private(set) var records: [String: ProgressRecord]

    init() {
        records = AppFiles.load([String: ProgressRecord].self, from: "progress.json") ?? [:]
    }

    func record(for key: String) -> ProgressRecord? { records[key] }

    func update(_ key: String, position: TimeInterval, duration: TimeInterval, finished: Bool = false) {
        records[key] = ProgressRecord(position: position, duration: duration, updatedAt: Date(), finished: finished)
        AppFiles.save(records, to: "progress.json")
    }

    func remove(_ key: String) {
        records[key] = nil
        AppFiles.save(records, to: "progress.json")
    }
}
