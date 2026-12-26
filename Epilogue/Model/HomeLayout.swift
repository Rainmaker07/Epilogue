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
    /// Book keys (server and book), in the order they were added.
    private(set) var readingList: [String]
    /// When each book was put on or taken off the list, so two devices can be combined.
    struct ReadingMark: Codable, Equatable {
        var on: Bool
        var date: Date
    }
    @ObservationIgnored private(set) var readingMarks: [String: ReadingMark]
    @ObservationIgnored var onReadingListChange: (() -> Void)?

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
        readingMarks = AppFiles.load([String: ReadingMark].self, from: "reading-list.json") ?? [:]
        readingList = []
        sortReadingList()
    }

    /// The list used to hold only book numbers; they now include the server, like everything else that syncs.
    func adoptOldReadingList(key: (String) -> String) {
        guard let old = defaults.stringArray(forKey: "home.readingList") else { return }
        defaults.removeObject(forKey: "home.readingList")
        for (index, id) in old.enumerated() where readingMarks[key(id)] == nil {
            readingMarks[key(id)] = ReadingMark(on: true, date: Date(timeIntervalSince1970: TimeInterval(index)))
        }
        readingListChanged()
    }

    private func sortReadingList() {
        let sorted = readingMarks.filter(\.value.on).sorted { ($0.value.date, $0.key) < ($1.value.date, $1.key) }.map(\.key)
        if sorted != readingList { readingList = sorted }
    }

    private func readingListChanged() {
        sortReadingList()
        AppFiles.save(readingMarks, to: "reading-list.json")
    }

    func mergeReadingList(_ data: Data) {
        guard let theirs = try? JSONDecoder().decode([String: ReadingMark].self, from: data) else { return }
        let merged = readingMarks.merging(theirs) { $0.date >= $1.date ? $0 : $1 }
        guard merged != readingMarks else { return }
        readingMarks = merged
        readingListChanged()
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

    func isInReadingList(_ key: String) -> Bool { readingList.contains(key) }

    func toggleReadingList(_ key: String) {
        readingMarks[key] = ReadingMark(on: !isInReadingList(key), date: Date())
        readingListChanged()
        onReadingListChange?()
    }
}

extension AppModel {
    var finishedBooks: [Book] {
        books.filter { isFinished($0) }
            .sorted { (lastPlayed($0) ?? .distantPast) > (lastPlayed($1) ?? .distantPast) }
    }

    var readingListBooks: [Book] {
        home.readingList.compactMap { book(key: $0) }.filter { !isFinished($0) }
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

    /// The next unfinished book of the series this one belongs to.
    func nextInSeries(after book: Book) -> Book? {
        guard let name = book.series, let list = series(named: name)?.books,
              let index = list.firstIndex(where: { $0.id == book.id }) else { return nil }
        return list[(index + 1)...].first { !isFinished($0) }
    }

    func books(for section: HomeSection) -> [Book] {
        switch section {
        case .stats: return []
        case .continueListening: return continueListening
        case .readingList: return readingListBooks
        case .recentlyAdded: return recentlyAddedBooks
        case .continueSeries: return continueSeries
        case .downloaded: return downloadedBooks
        case .finished: return finishedBooks
        }
    }
}
