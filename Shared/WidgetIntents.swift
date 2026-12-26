import AppIntents

/// The play button on the widget. Runs inside the app, without opening it;
/// the widget extension only needs the type, so the body is compiled for the app only.
struct PlayWidgetBookIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Book from Widget"
    static let isDiscoverable = false

    @Parameter(title: "Book")
    var bookID: String

    init() {}
    init(bookID: String) { self.bookID = bookID }

    func perform() async throws -> some IntentResult {
        #if EPILOGUE_APP
        await AppContext.shared.playFromWidget(bookID)
        #endif
        return .result()
    }
}
