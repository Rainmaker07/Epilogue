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
    /// Last edit time; the newest edit wins when syncing between devices.
    var modified: Date = .distantPast

    init() {}

    enum CodingKeys: String, CodingKey {
        case subtitle, authorOverride, narrators, series, seriesIndex, tags, language, notes, modified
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
        modified = try c.decodeIfPresent(Date.self, forKey: .modified) ?? .distantPast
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
    /// When it was first finished; listening again doesn't move it.
    var finishedOn: Date?

    var fraction: Double { duration > 0 ? min(1, max(0, position / duration)) : 0 }
}

enum AppFiles {
    static var directory: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Epilogue", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // Files are encoded and written here, in order, so saving never holds up the screen.
    private static let queue = DispatchQueue(label: "epilogue.files", qos: .utility)

    static func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = queue.sync(execute: { try? Data(contentsOf: directory.appendingPathComponent(name)) }) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ value: T, to name: String) {
        queue.async {
            guard let data = try? JSONEncoder().encode(value) else { return }
            try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
        }
    }

    /// Waits until everything is on disk (used when the app goes to the background).
    static func flush() { queue.sync {} }
}

@MainActor @Observable
final class OverlayStore {
    private(set) var overlays: [String: BookOverlay]
    @ObservationIgnored var onChange: (() -> Void)?

    init() {
        overlays = AppFiles.load([String: BookOverlay].self, from: "overlays.json") ?? [:]
    }

    func overlay(for key: String) -> BookOverlay {
        overlays[key] ?? BookOverlay()
    }

    func set(_ overlay: BookOverlay, for key: String) {
        var stamped = overlay
        stamped.modified = Date()
        overlays[key] = stamped   // kept even when empty, so a clear syncs to other devices
        AppFiles.save(overlays, to: "overlays.json")
        onChange?()
    }

    /// Merges another device's overlays; the newer edit per book wins. Returns true if anything changed.
    func merge(_ data: Data) -> Bool {
        guard let remote = try? JSONDecoder().decode([String: BookOverlay].self, from: data) else { return false }
        var changed = false
        for (key, value) in remote {
            if let local = overlays[key], local.modified >= value.modified { continue }
            overlays[key] = value
            changed = true
        }
        if changed { AppFiles.save(overlays, to: "overlays.json") }
        return changed
    }
}

@MainActor @Observable
final class ProgressStore {
    private(set) var records: [String: ProgressRecord] { didSet { revision += 1 } }
    /// Goes up with every change, so lists built from the records know when to rebuild.
    @ObservationIgnored private(set) var revision = 0
    @ObservationIgnored var onChange: (() -> Void)?

    init() {
        records = AppFiles.load([String: ProgressRecord].self, from: "progress.json") ?? [:]
    }

    func record(for key: String) -> ProgressRecord? { records[key] }

    func update(_ key: String, position: TimeInterval, duration: TimeInterval, finished: Bool = false, date: Date = Date()) {
        let old = records[key]
        // A record from before this was kept: the day it was last saved as finished is the best there is.
        let first = old?.finishedOn ?? (old?.finished == true ? old?.updatedAt : nil)
        records[key] = ProgressRecord(position: position, duration: duration, updatedAt: date, finished: finished,
                                      finishedOn: first ?? (finished ? date : nil))
        AppFiles.save(records, to: "progress.json")
        onChange?()
    }

    /// Before a finished book is played again: keeps the day it was finished, which Plex is about to forget.
    func keepFinishDate(_ key: String, _ date: Date) {
        guard records[key]?.finishedOn == nil else { return }
        var record = records[key] ?? ProgressRecord(position: 0, duration: 0, updatedAt: .distantPast)
        record.finishedOn = date
        records[key] = record
        AppFiles.save(records, to: "progress.json")
        onChange?()
    }

    /// Resets a book to unplayed. Stored as a fresh zero record so the reset syncs to other devices.
    func remove(_ key: String) {
        let duration = records[key]?.duration ?? 0
        records[key] = ProgressRecord(position: 0, duration: duration, updatedAt: Date(), finished: false)
        AppFiles.save(records, to: "progress.json")
        onChange?()
    }

    func merge(_ data: Data) -> Bool {
        guard let remote = try? JSONDecoder().decode([String: ProgressRecord].self, from: data) else { return false }
        var changed = false
        for (key, value) in remote {
            if let local = records[key], local.updatedAt >= value.updatedAt { continue }
            records[key] = value
            changed = true
        }
        if changed { AppFiles.save(records, to: "progress.json") }
        return changed
    }
}
