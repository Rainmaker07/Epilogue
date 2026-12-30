import Foundation
import Observation

// MARK: - Files

/// Shared code saves small files through this. The Apple TV only keeps preferences for good, so they go there.
enum AppFiles {
    /// For files that can be fetched again, such as looked-up lyrics.
    static var directory: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0] }

    static func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        UserDefaults.standard.data(forKey: "tv.file.\(name)").flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    static func save<T: Encodable>(_ value: T, to name: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: "tv.file.\(name)")
    }
}

// MARK: - Home layout

enum TVHomeSection: String, CaseIterable, Codable, Identifiable {
    case stats, continueListening, readingList, recentBooks, recentMusic, finished
    var id: String { rawValue }
    var title: String {
        switch self {
        case .stats: return "Listening Stats"
        case .continueListening: return "Continue Listening"
        case .readingList: return "Reading List"
        case .recentBooks: return "Recently Added Audiobooks"
        case .recentMusic: return "Recently Added Music"
        case .finished: return "Finished"
        }
    }
}

struct TVHomeEntry: Codable, Identifiable, Hashable {
    var section: TVHomeSection
    var enabled: Bool
    var id: String { section.rawValue }
}

/// Which Home sections show, and in what order. Saved on this Apple TV.
@MainActor @Observable
final class TVHomeLayout {
    static let shared = TVHomeLayout()
    private let key = "tv.home.sections"
    var entries: [TVHomeEntry] { didSet { save() } }

    init() {
        let defaults = TVHomeSection.allCases.map { TVHomeEntry(section: $0, enabled: $0 != .finished) }
        if let data = UserDefaults.standard.data(forKey: "tv.home.sections"),
           let stored = try? JSONDecoder().decode([TVHomeEntry].self, from: data) {
            var merged = stored
            for entry in defaults where !merged.contains(where: { $0.section == entry.section }) { merged.append(entry) }
            entries = merged
        } else {
            entries = defaults
        }
    }

    func move(_ section: TVHomeSection, by delta: Int) {
        guard let index = entries.firstIndex(where: { $0.section == section }) else { return }
        let target = index + delta
        guard entries.indices.contains(target) else { return }
        entries.swapAt(index, target)
    }

    func toggle(_ section: TVHomeSection) {
        guard let index = entries.firstIndex(where: { $0.section == section }) else { return }
        entries[index].enabled.toggle()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: key) }
    }
}

// MARK: - Listening stats

/// Seconds listened per day and per-book listening sessions, kept on this Apple TV.
@MainActor @Observable
final class TVStats {
    static let shared = TVStats()
    private let key = "tv.stats.daily"
    private let historyKey = "tv.stats.history"
    /// Audiobooks. (Until music got its own list, songs were counted here too.)
    private(set) var daily: [String: Double]
    private(set) var musicDaily: [String: Double]
    private let musicKey = "tv.stats.music"
    private(set) var sessions: [String: [Session]]

    /// One stretch of listening to one book (stretches less than 10 minutes apart are joined).
    struct Session: Codable, Identifiable, Hashable {
        var id = UUID()
        var end: Date
        var from: TimeInterval
        var to: TimeInterval
        var seconds: TimeInterval
    }

    // Listening is collected for a few seconds before it is written, so nothing redraws twice a second.
    @ObservationIgnored private var pendingSeconds: Double = 0
    @ObservationIgnored private var pendingBook: String?
    @ObservationIgnored private var pendingFrom: TimeInterval = 0
    @ObservationIgnored private var pendingPosition: TimeInterval = 0

    init() {
        daily = (UserDefaults.standard.dictionary(forKey: "tv.stats.daily") as? [String: Double]) ?? [:]
        musicDaily = (UserDefaults.standard.dictionary(forKey: "tv.stats.music") as? [String: Double]) ?? [:]
        sessions = UserDefaults.standard.data(forKey: "tv.stats.history")
            .flatMap { try? JSONDecoder().decode([String: [Session]].self, from: $0) } ?? [:]
    }

    private static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    func add(_ seconds: Double, bookID: String?, position: TimeInterval) {
        if bookID != pendingBook { flush() }
        if pendingSeconds == 0 { pendingFrom = position }
        pendingBook = bookID
        pendingSeconds += seconds
        pendingPosition = position
        if pendingSeconds >= 10 { flush() }
    }

    func flush() {
        guard pendingSeconds > 0 else { return }
        let seconds = pendingSeconds
        pendingSeconds = 0
        guard let book = pendingBook else {
            musicDaily[Self.dayKey(Date()), default: 0] += seconds
            UserDefaults.standard.set(musicDaily, forKey: musicKey)
            return
        }
        daily[Self.dayKey(Date()), default: 0] += seconds
        UserDefaults.standard.set(daily, forKey: key)
        var list = sessions[book] ?? []
        if var last = list.last, Date().timeIntervalSince(last.end) < 600 {
            last.end = Date()
            last.to = pendingPosition
            last.seconds += seconds
            list[list.count - 1] = last
        } else {
            list.append(Session(end: Date(), from: pendingFrom, to: pendingPosition, seconds: seconds))
        }
        sessions[book] = Array(list.suffix(40))
        // tvOS keeps preferences small: only the most recently heard books are remembered.
        if sessions.count > 60, let oldest = sessions.min(by: { ($0.value.last?.end ?? .distantPast) < ($1.value.last?.end ?? .distantPast) }) {
            sessions[oldest.key] = nil
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(sessions), forKey: historyKey)
    }

    func history(for bookID: String) -> [Session] { (sessions[bookID] ?? []).reversed() }

    /// Forgets per-book history (another server's books have other IDs).
    func clearHistory() {
        pendingSeconds = 0
        sessions = [:]
        UserDefaults.standard.removeObject(forKey: historyKey)
    }

    var today: Double { daily[Self.dayKey(Date())] ?? 0 }

    /// The last `count` days, oldest first.
    func days(_ count: Int, music: Bool) -> [(date: Date, seconds: Double)] {
        let totals = music ? musicDaily : daily
        return (0..<count).reversed().compactMap { offset in
            Calendar.current.date(byAdding: .day, value: -offset, to: Date()).map { (date: $0, seconds: totals[Self.dayKey($0)] ?? 0) }
        }
    }

    /// Listening per month of a year (12 values).
    func monthly(_ year: Int, music: Bool) -> [Double] {
        var months = [Double](repeating: 0, count: 12)
        for (day, seconds) in music ? musicDaily : daily {
            let parts = day.split(separator: "-").compactMap { Int($0) }
            if parts.count == 3, parts[0] == year, (1...12).contains(parts[1]) { months[parts[1] - 1] += seconds }
        }
        return months
    }

    var thisWeek: Double {
        (0..<7).reduce(0) { total, offset in
            let day = Calendar.current.date(byAdding: .day, value: -offset, to: Date()) ?? Date()
            return total + (daily[Self.dayKey(day)] ?? 0)
        }
    }

    /// Consecutive days (ending today, or yesterday if nothing played yet today) with at least a minute of listening.
    var streak: Int {
        var count = 0
        var day = Date()
        if today < 60, let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: day) { day = yesterday }
        while (daily[Self.dayKey(day)] ?? 0) >= 60 {
            count += 1
            guard let previous = Calendar.current.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }
}

// MARK: - Bookmarks

struct TVBookmark: Codable, Identifiable, Hashable {
    var id = UUID()
    var position: TimeInterval
    var title: String
    var date = Date()
}

/// Bookmarks per book, kept on this Apple TV.
@MainActor @Observable
final class TVBookmarks {
    static let shared = TVBookmarks()
    private let key = "tv.bookmarks"
    private(set) var books: [String: [TVBookmark]]

    init() {
        books = UserDefaults.standard.data(forKey: "tv.bookmarks")
            .flatMap { try? JSONDecoder().decode([String: [TVBookmark]].self, from: $0) } ?? [:]
    }

    func list(for bookID: String) -> [TVBookmark] { (books[bookID] ?? []).sorted { $0.position < $1.position } }

    func add(bookID: String, position: TimeInterval, title: String) {
        // Pressing twice in a row shouldn't leave two bookmarks at the same place.
        if books[bookID]?.contains(where: { abs($0.position - position) < 5 }) == true { return }
        books[bookID, default: []].append(TVBookmark(position: position, title: title))
        save()
    }

    func remove(_ id: UUID, bookID: String) {
        books[bookID]?.removeAll { $0.id == id }
        save()
    }

    func clear() {
        books = [:]
        save()
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(books), forKey: key) }
}
