import Foundation
import Observation

enum HomeSection: String, CaseIterable, Codable, Identifiable, Hashable {
    case stats, continueListening, readingList, recentlyAdded, continueSeries, downloaded, finished
    var id: String { rawValue }

    var title: String {
        switch self {
        case .stats: return "Stats"
        case .continueListening: return "Continue Listening"
        case .readingList: return "Reading List"
        case .recentlyAdded: return "Recently Added"
        case .continueSeries: return "Continue Series"
        case .downloaded: return "Downloaded"
        case .finished: return "Finished"
        }
    }
}

enum StatTile: String, CaseIterable, Codable, Identifiable, Hashable {
    case listeningTime, listeningStreak, booksFinished
    var id: String { rawValue }

    var title: String {
        switch self {
        case .listeningTime: return "Listening Time"
        case .listeningStreak: return "Listening Streak"
        case .booksFinished: return "Books Finished"
        }
    }
}

struct LayoutEntry<ID: Codable & Hashable>: Codable, Hashable, Identifiable {
    var id: ID
    var enabled = true
}

/// Which sections the Home screen shows, and in what order. Also holds the reading list.
@MainActor @Observable
final class HomeLayoutStore {
    var sections: [LayoutEntry<HomeSection>]
    var tiles: [LayoutEntry<StatTile>]
    private(set) var readingList: [String]

    @ObservationIgnored private let defaults = UserDefaults.standard

    init() {
        func load<T: Codable & Hashable & CaseIterable>(_ key: String, _ type: T.Type) -> [LayoutEntry<T>] {
            var saved = (UserDefaults.standard.data(forKey: key))
                .flatMap { try? JSONDecoder().decode([LayoutEntry<T>].self, from: $0) } ?? []
            // New options added in later versions show up at the end.
            for option in T.allCases where !saved.contains(where: { $0.id == option }) {
                saved.append(LayoutEntry(id: option))
            }
            return saved
        }
        sections = load("home.sections", HomeSection.self)
        tiles = load("home.tiles", StatTile.self)
        readingList = UserDefaults.standard.stringArray(forKey: "home.readingList") ?? []
    }

    func save() {
        defaults.set(try? JSONEncoder().encode(sections), forKey: "home.sections")
        defaults.set(try? JSONEncoder().encode(tiles), forKey: "home.tiles")
    }

    func reset() {
        sections = HomeSection.allCases.map { LayoutEntry(id: $0) }
        tiles = StatTile.allCases.map { LayoutEntry(id: $0) }
        save()
    }

    // MARK: Reading list

    func isInReadingList(_ id: String) -> Bool { readingList.contains(id) }

    func toggleReadingList(_ id: String) {
        if let index = readingList.firstIndex(of: id) { readingList.remove(at: index) } else { readingList.append(id) }
        defaults.set(readingList, forKey: "home.readingList")
    }
}

extension AppModel {
    var finishedBooks: [Book] {
        books.filter { isFinished($0) }
            .sorted { (lastPlayed($0) ?? .distantPast) > (lastPlayed($1) ?? .distantPast) }
    }

    var readingListBooks: [Book] {
        home.readingList.compactMap { book($0) }.filter { !isFinished($0) }
    }

    /// The next unplayed book of each series you've been reading.
    var continueSeries: [Book] {
        var found: [(Book, Date)] = []
        for group in series {
            let list = group.books
            guard let lastFinished = list.lastIndex(where: { isFinished($0) }),
                  let next = list[(lastFinished + 1)...].first(where: { !isFinished($0) }),
                  progressFraction(next) == 0 else { continue }
            found.append((next, lastPlayed(list[lastFinished]) ?? .distantPast))
        }
        return found.sorted { $0.1 > $1.1 }.map(\.0)
    }

    func books(for section: HomeSection) -> [Book] {
        switch section {
        case .stats: return []
        case .continueListening: return continueListening
        case .readingList: return readingListBooks
        case .recentlyAdded: return books.sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }
        case .continueSeries: return continueSeries
        case .downloaded: return downloadedBooks
        case .finished: return finishedBooks
        }
    }
}
