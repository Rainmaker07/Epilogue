import Foundation
import Observation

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

/// Seconds listened per day, kept on this Apple TV.
@MainActor @Observable
final class TVStats {
    static let shared = TVStats()
    private let key = "tv.stats.daily"
    private(set) var daily: [String: Double]

    init() { daily = (UserDefaults.standard.dictionary(forKey: "tv.stats.daily") as? [String: Double]) ?? [:] }

    private static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private var lastSave = Date.distantPast

    func add(_ seconds: Double) {
        daily[Self.dayKey(Date()), default: 0] += seconds
        if Date().timeIntervalSince(lastSave) > 20 {
            lastSave = Date()
            UserDefaults.standard.set(daily, forKey: key)
        }
    }

    var today: Double { daily[Self.dayKey(Date())] ?? 0 }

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
