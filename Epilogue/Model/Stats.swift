import Foundation
import Observation

struct DayStat: Identifiable, Hashable {
    let date: Date
    let seconds: TimeInterval
    var id: Date { date }
}

/// Counts how much audio you actually listen to (in book time, so 2× speed counts double).
@MainActor @Observable
final class StatsStore {
    struct Snapshot: Codable {
        var days: [String: TimeInterval] = [:]
        var books: [String: TimeInterval] = [:]
    }

    private(set) var data: Snapshot
    @ObservationIgnored private var unsaved: TimeInterval = 0

    init() {
        data = AppFiles.load(Snapshot.self, from: "stats.json") ?? Snapshot()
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
    }

    var total: TimeInterval { data.days.values.reduce(0, +) }

    func daily(_ count: Int) -> [DayStat] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (0..<count).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return DayStat(date: date, seconds: data.days[Self.dayKey(date)] ?? 0)
        }
    }

    /// Consecutive days with at least a minute of listening, counting back from today (or yesterday).
    var streak: Int {
        let calendar = Calendar.current
        var day = calendar.startOfDay(for: Date())
        if (data.days[Self.dayKey(day)] ?? 0) < 60, let yesterday = calendar.date(byAdding: .day, value: -1, to: day) {
            day = yesterday
        }
        var count = 0
        while (data.days[Self.dayKey(day)] ?? 0) >= 60 {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }
}
