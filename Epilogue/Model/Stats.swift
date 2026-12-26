import Foundation
import Observation

struct DayStat: Identifiable, Hashable {
    let date: Date
    let seconds: TimeInterval
    var id: Date { date }
}

/// Counts how much audio you actually listen to (in book time, so 2× speed counts double).
/// Each device records its own totals; with iCloud sync the devices' totals are added together.
@MainActor @Observable
final class StatsStore {
    struct Snapshot: Codable, Equatable {
        /// Audiobooks. Until music got its own list, songs were counted here too.
        var days: [String: TimeInterval] = [:]
        var books: [String: TimeInterval] = [:]
        var music: [String: TimeInterval]?

        /// Music counted in `days` by older versions: part of the total, but not of any day in particular.
        var mixedInMusic: TimeInterval { max(0, (books[StatsStore.musicKey] ?? 0) - (music ?? [:]).values.reduce(0, +)) }
    }

    nonisolated static let musicKey = "music:listening"

    /// One stretch of listening to one book (stretches less than 10 minutes apart are joined).
    struct Session: Codable, Identifiable, Hashable {
        var id = UUID()
        var start: Date
        var end: Date
        var from: TimeInterval
        var to: TimeInterval
        var seconds: TimeInterval
    }

    /// Per-book listening history of this device.
    private(set) var sessions: [String: [Session]] = AppFiles.load([String: [Session]].self, from: "history.json") ?? [:]

    /// The same from your other devices, by iCloud key.
    private(set) var remoteSessions: [String: [String: [Session]]] = AppFiles.load([String: [String: [Session]]].self, from: "history-remote.json") ?? [:]

    func history(for bookKey: String) -> [Session] {
        let others = remoteSessions.values.flatMap { $0[bookKey] ?? [] }
        return ((sessions[bookKey] ?? []) + others).sorted { $0.end > $1.end }
    }

    static var historyKey: String { "history.\(deviceID)" }

    /// What the other devices get: the last year, and not every session of a book listened to in tiny bits.
    func recentSessions() -> [String: [Session]] {
        let limit = Date().addingTimeInterval(-365 * 86_400)
        return sessions.mapValues { Array($0.filter { $0.end > limit }.suffix(40)) }.filter { !$0.value.isEmpty }
    }

    func mergeRemoteHistory(key: String, data: Data) {
        guard key != Self.historyKey, let list = try? JSONDecoder().decode([String: [Session]].self, from: data),
              remoteSessions[key] != list else { return }
        remoteSessions[key] = list
        AppFiles.save(remoteSessions, to: "history-remote.json")
    }

    private func record(_ seconds: TimeInterval, bookKey: String, position: TimeInterval, since start: Date) {
        guard !bookKey.hasPrefix("music:") else { return }      // history is for books only
        let now = Date()
        var list = sessions[bookKey] ?? []
        if var last = list.last, now.timeIntervalSince(last.end) < 600 {
            last.end = now
            // Jumping back doesn't undo what was heard: a session covers everything from its first to its last spot.
            last.from = min(last.from, max(0, position - seconds))
            last.to = max(last.to, position)
            last.seconds += seconds
            list[list.count - 1] = last
        } else {
            list.append(Session(start: start, end: now, from: max(0, position - seconds), to: position, seconds: seconds))
        }
        if list.count > 200 { list.removeFirst(list.count - 200) }
        sessions[bookKey] = list
    }

    private(set) var data: Snapshot
    private(set) var remote: [String: Snapshot]
    @ObservationIgnored private var unsaved: TimeInterval = 0
    @ObservationIgnored var onChange: (() -> Void)?

    static let deviceID: String = {
        let key = "sync.deviceID"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let created = UUID().uuidString
        UserDefaults.standard.set(created, forKey: key)
        return created
    }()

    /// The iCloud key this device writes its totals to.
    static var syncKey: String { "stats.\(deviceID)" }

    init() {
        data = AppFiles.load(Snapshot.self, from: "stats.json") ?? Snapshot()
        remote = AppFiles.load([String: Snapshot].self, from: "stats-remote.json") ?? [:]
        sessions[Self.musicKey] = nil
    }

    private static let dayCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }()

    static func dayKey(_ date: Date) -> String {
        let parts = dayCalendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    // Listening arrives every half second. It's collected here and added every 10 seconds,
    // so screens that show statistics aren't redrawn twice a second.
    @ObservationIgnored private var pendingSeconds: TimeInterval = 0
    @ObservationIgnored private var pendingKey = ""
    @ObservationIgnored private var pendingPosition: TimeInterval = 0
    @ObservationIgnored private var pendingSince = Date()

    func add(_ seconds: TimeInterval, bookKey: String, position: TimeInterval = 0) {
        if bookKey != pendingKey { commitPending() }
        if pendingSeconds == 0 { pendingSince = Date() }
        pendingKey = bookKey
        pendingSeconds += seconds
        pendingPosition = position
        if pendingSeconds >= 10 { commitPending() }
        if unsaved >= 30 { flush() }
    }

    private func commitPending() {
        guard pendingSeconds > 0 else { return }
        let seconds = pendingSeconds
        pendingSeconds = 0
        record(seconds, bookKey: pendingKey, position: pendingPosition, since: pendingSince)
        let day = Self.dayKey(Date())
        if pendingKey == Self.musicKey {
            data.music = (data.music ?? [:]).merging([day: seconds], uniquingKeysWith: +)
        } else {
            data.days[day, default: 0] += seconds
        }
        data.books[pendingKey, default: 0] += seconds
        unsaved += seconds
    }

    func flush() {
        commitPending()
        guard unsaved > 0 else { return }
        AppFiles.save(data, to: "stats.json")
        AppFiles.save(sessions, to: "history.json")
        unsaved = 0
        onChange?()
    }

    func mergeRemote(key: String, data newData: Data) {
        guard key != Self.syncKey, let snapshot = try? JSONDecoder().decode(Snapshot.self, from: newData),
              remote[key] != snapshot else { return }
        remote[key] = snapshot
        AppFiles.save(remote, to: "stats-remote.json")
    }

    // MARK: Totals across all devices

    private var snapshots: [Snapshot] { [data] + remote.values }

    private func totals(_ part: (Snapshot) -> [String: TimeInterval]) -> [String: TimeInterval] {
        snapshots.reduce(into: [:]) { result, snapshot in result.merge(part(snapshot), uniquingKeysWith: +) }
    }

    /// Audiobook listening per day.
    var dayTotals: [String: TimeInterval] { totals(\.days) }
    var musicDayTotals: [String: TimeInterval] { totals { $0.music ?? [:] } }

    func today(music: Bool = false) -> TimeInterval {
        (music ? musicDayTotals : dayTotals)[Self.dayKey(Date())] ?? 0
    }

    var bookSeconds: [String: TimeInterval] {
        totals(\.books)
    }

    var total: TimeInterval {
        max(0, dayTotals.values.reduce(0, +) - snapshots.reduce(0) { $0 + $1.mixedInMusic })
    }

    var musicTotal: TimeInterval { bookSeconds[Self.musicKey] ?? 0 }

    /// Listening per month of a year (12 values).
    func monthly(_ year: Int, music: Bool = false) -> [TimeInterval] {
        var months = [TimeInterval](repeating: 0, count: 12)
        for (day, seconds) in music ? musicDayTotals : dayTotals {
            let parts = day.split(separator: "-").compactMap { Int($0) }
            if parts.count == 3, parts[0] == year, (1...12).contains(parts[1]) { months[parts[1] - 1] += seconds }
        }
        return months
    }

    /// Years with any listening, newest first.
    var years: [Int] {
        let found = Set((Array(dayTotals.keys) + musicDayTotals.keys).compactMap { Int($0.prefix(4)) })
        return found.sorted(by: >)
    }

    func daily(_ count: Int, music: Bool = false) -> [DayStat] {
        let totals = music ? musicDayTotals : dayTotals
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (0..<count).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return DayStat(date: date, seconds: totals[Self.dayKey(date)] ?? 0)
        }
    }

    /// Consecutive days with at least a minute of listening, counting back from today (or yesterday).
    var streak: Int {
        let totals = dayTotals
        let calendar = Calendar.current
        var day = calendar.startOfDay(for: Date())
        if (totals[Self.dayKey(day)] ?? 0) < 60, let yesterday = calendar.date(byAdding: .day, value: -1, to: day) {
            day = yesterday
        }
        var count = 0
        while (totals[Self.dayKey(day)] ?? 0) >= 60 {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }
}
