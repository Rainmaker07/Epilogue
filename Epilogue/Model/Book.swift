import Foundation

/// A book as Epilogue shows it: Plex album data merged with Epilogue's own metadata overlay.
struct Book: Identifiable, Hashable {
    let id: String
    var title: String
    var sortTitle: String
    var plexAuthor: String
    var authorID: String?
    var summary: String
    var thumb: String?
    var year: Int?
    /// `yyyy-MM-dd`, as Plex stores `originallyAvailableAt`.
    var releaseDate: String?
    var publisher: String?
    var genres: [String]
    var collections: [String]
    var moods: [String]
    var addedAt: Date?
    var updatedAt: Date?
    var lastViewedAt: Date?
    var trackCount: Int
    var viewedTrackCount: Int
    var duration: TimeInterval?
    var sectionID: String?
    var overlay: BookOverlay
    /// Narrators read from the files' tags; used only when none were entered by hand.
    var embeddedNarrators: [String] = []

    init(plex m: PlexMetadata, overlay: BookOverlay) {
        id = m.ratingKey
        title = m.title
        sortTitle = m.titleSort ?? m.title
        plexAuthor = m.parentTitle ?? "Unknown Author"
        authorID = m.parentRatingKey
        summary = m.summary ?? ""
        thumb = m.thumb
        year = m.year
        releaseDate = m.originallyAvailableAt.map { String($0.prefix(10)) }
        publisher = m.studio
        genres = m.genres.map(\.tag)
        collections = m.collections.map(\.tag)
        moods = m.moods.map(\.tag)
        addedAt = m.addedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        updatedAt = m.updatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        lastViewedAt = m.lastViewedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        trackCount = m.leafCount ?? 0
        viewedTrackCount = m.viewedLeafCount ?? 0
        duration = m.duration.map { TimeInterval($0) / 1000 }
        sectionID = m.librarySectionID
        self.overlay = overlay
    }

    // MARK: Merged values

    var author: String { overlay.authorOverride?.nonEmpty ?? plexAuthor }
    var subtitle: String? { overlay.subtitle?.nonEmpty }
    var narrators: [String] { overlay.narrators.isEmpty ? embeddedNarrators : overlay.narrators }
    var series: String? { overlay.series?.nonEmpty ?? collections.first }
    var seriesIndex: String? { overlay.seriesIndex?.nonEmpty }
    var tags: [String] { overlay.tags }
    var language: String? { overlay.language?.nonEmpty }

    var seriesLabel: String? {
        guard let series else { return nil }
        if let seriesIndex { return "\(series) · Book \(seriesIndex)" }
        return series
    }

    var isFinished: Bool { trackCount > 0 && viewedTrackCount >= trackCount }

    var displayYear: String? {
        if let year { return String(year) }
        if let releaseDate, releaseDate.count >= 4 { return String(releaseDate.prefix(4)) }
        return nil
    }
}

struct Author: Identifiable, Hashable {
    let id: String
    var name: String
    var sortName: String
    var thumb: String?
    var summary: String

    init(plex m: PlexMetadata) {
        id = m.ratingKey
        name = m.title
        sortName = m.titleSort ?? m.title
        thumb = m.thumb
        summary = m.summary ?? ""
    }
}

extension Book {
    /// Whether a search finds this book.
    func matches(_ text: String) -> Bool {
        // "Standard" matching also finds Müller when you type muller.
        [title, author, series ?? "", subtitle ?? ""].contains { $0.localizedStandardContains(text) }
            || narrators.contains { $0.localizedStandardContains(text) }
            || tags.contains { $0.localizedStandardContains(text) }
    }
}

struct SeriesGroup: Identifiable, Hashable {
    var id: String { isPlaylist ? "playlist:\(playlistID)" : name }
    let name: String
    let books: [Book]
    /// True for a Plex playlist (as opposed to a series).
    var isPlaylist = false
    /// Two playlists can have the same name, so they're told apart by this.
    var playlistID = ""
}

enum Route: Hashable {
    case book(String)
    case author(String)
    case series(String)
    case collection(String)
    case genre(String)
    case narrator(String)
    case homeList(HomeSection)
    case bookPlaylist(String)
}
