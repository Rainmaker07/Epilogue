import AppIntents
import Foundation

enum EpilogueIntentError: Error, CustomLocalizedStringResourceConvertible {
    case notReady

    var localizedStringResource: LocalizedStringResource {
        "Epilogue couldn't load your library. Open the app and check your Plex connection."
    }
}

// MARK: - Book entity (lets Siri and Shortcuts pick a book by name)

struct BookEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Audiobook"
    static let defaultQuery = BookQuery()

    var id: String
    var title: String
    var author: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(author)")
    }

    @MainActor
    init(book: Book) {
        id = book.id
        title = book.title
        author = book.author
    }
}

@MainActor
private func libraryEntities() async -> [BookEntity] {
    let context = AppContext.shared
    _ = await context.ensureReady(timeout: 10)
    return context.model.books.map { BookEntity(book: $0) }
}

struct BookQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [BookEntity] {
        await libraryEntities().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [BookEntity] {
        await libraryEntities().filter {
            $0.title.localizedStandardContains(string) || $0.author.localizedStandardContains(string)
        }
    }

    @MainActor
    func suggestedEntities() async throws -> [BookEntity] {
        // Siri only knows the names listed here: the books you're reading first, then the rest.
        _ = await libraryEntities()
        let model = AppContext.shared.model
        var seen = Set<String>()
        return (model.continueListening + model.books).filter { seen.insert($0.id).inserted }
            .prefix(200).map { BookEntity(book: $0) }
    }
}

// MARK: - Intents

struct ResumeListeningIntent: AppIntent {
    static let title: LocalizedStringResource = "Resume Listening"
    static let description = IntentDescription("Continues your most recent audiobook.")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        let context = AppContext.shared
        guard await context.ensureReady() else { throw EpilogueIntentError.notReady }
        if context.player.book != nil {
            context.player.play()
        } else if let book = context.model.continueListening.first ?? context.model.books.first {
            await context.player.start(book, model: context.model)
        }
        return .result()
    }
}

struct PlayBookIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Audiobook"
    static let description = IntentDescription("Plays a book from your library, resuming where you left off.")
    static let openAppWhenRun: Bool = true

    @Parameter(title: "Book")
    var book: BookEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        let context = AppContext.shared
        guard await context.ensureReady(), let match = context.model.book(book.id) else {
            throw EpilogueIntentError.notReady
        }
        await context.player.start(match, model: context.model)
        return .result()
    }
}

struct PauseIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause"
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        let context = AppContext.shared
        if context.music.isActive { context.music.pause() } else { context.player.pause() }
        return .result()
    }
}

struct SkipForwardIntent: AppIntent {
    static let title: LocalizedStringResource = "Skip Forward"
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AppContext.shared.player.skipForward()
        return .result()
    }
}

struct SkipBackIntent: AppIntent {
    static let title: LocalizedStringResource = "Skip Back"
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AppContext.shared.player.skipBackward()
        return .result()
    }
}

struct SleepTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Sleep Timer"
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Minutes", default: 30)
    var minutes: Int

    @MainActor
    func perform() async throws -> some IntentResult {
        let context = AppContext.shared
        if context.music.isActive { context.music.pause(after: minutes) }
        else { context.player.setSleepTimer(minutes > 0 ? .minutes(minutes) : nil) }
        return .result()
    }
}

struct AddBookmarkIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Bookmark"
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        let context = AppContext.shared
        if let book = context.player.book {
            context.model.bookmarks.add(
                Bookmark(position: context.player.position, chapterTitle: context.player.currentChapter?.title, note: ""),
                for: context.model.key(book.id)
            )
        }
        return .result()
    }
}

struct EpilogueShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ResumeListeningIntent(),
            phrases: [
                "Resume \(.applicationName)",
                "Continue my audiobook in \(.applicationName)",
                "Resume my book in \(.applicationName)",
            ],
            shortTitle: "Resume",
            systemImageName: "play.fill"
        )
        AppShortcut(
            intent: PlayBookIntent(),
            phrases: ["Play \(\.$book) in \(.applicationName)"],
            shortTitle: "Play a Book",
            systemImageName: "book.fill"
        )
        AppShortcut(
            intent: PauseIntent(),
            phrases: ["Pause \(.applicationName)"],
            shortTitle: "Pause",
            systemImageName: "pause.fill"
        )
        AppShortcut(
            intent: SleepTimerIntent(),
            phrases: ["Set a sleep timer in \(.applicationName)"],
            shortTitle: "Sleep Timer",
            systemImageName: "moon.fill"
        )
        AppShortcut(
            intent: AddBookmarkIntent(),
            phrases: ["Add a bookmark in \(.applicationName)"],
            shortTitle: "Bookmark",
            systemImageName: "bookmark.fill"
        )
    }
}
