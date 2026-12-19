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
        var days: [String: TimeInterval] = [:]
        var books: [String: TimeInterval] = [:]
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
    }

    static func dayKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    func add(_ seconds: TimeInterval, bookKey: String) {
        data.days[Self.dayKey(Date()), default: 0] += seconds
        data.books[bookKey, default: 0] += seconds
        unsaved += seconds
        if unsaved >= 30 { flush() }
    }

    func flush() {
        guard unsaved > 0 else { return }
        AppFiles.save(data, to: "stats.json")
        unsaved = 0
        onChange?()
    }

    func exportData() -> Data? { try? JSONEncoder().encode(data) }

    func mergeRemote(key: String, data newData: Data) {
        guard key != Self.syncKey, let snapshot = try? JSONDecoder().decode(Snapshot.self, from: newData),
              remote[key] != snapshot else { return }
        remote[key] = snapshot
        AppFiles.save(remote, to: "stats-remote.json")
    }

    // MARK: Totals across all devices

    var dayTotals: [String: TimeInterval] {
        var result = data.days
        for snapshot in remote.values {
            for (day, seconds) in snapshot.days { result[day, default: 0] += seconds }
        }
        return result
    }

    var bookSeconds: [String: TimeInterval] {
        var result = data.books
        for snapshot in remote.values {
            for (book, seconds) in snapshot.books { result[book, default: 0] += seconds }
        }
        return result
    }

    var total: TimeInterval { dayTotals.values.reduce(0, +) }

    func daily(_ count: Int) -> [DayStat] {
        let totals = dayTotals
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
