import CoreSpotlight
import SwiftUI

/// Only for the one thing SwiftUI has no place for: the system handing over downloads that finished while the app was closed.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        AppContext.shared.model.downloads.handleBackgroundEvents(completionHandler)
    }
}

@main
struct EpilogueApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let context = AppContext.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(context.model)
                .environment(context.player)
                .environment(context.music)
                .tint(Color.accentColor)
                .task { context.start() }
                .onOpenURL { url in Task { await context.open(url) } }
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }
                    Task { await context.show(bookID: id) }
                }
        }
    }
}

/// One shared model and player, also used by Siri and Shortcuts intents.
@MainActor
final class AppContext {
    static let shared = AppContext()
    let model: AppModel
    let player: PlayerEngine
    let music: MusicEngine
    /// The Apple Watch remote.
    private let watch: WatchBridge
    private var started = false

    private init() {
        let model = AppModel()
        self.model = model
        player = PlayerEngine()
        music = MusicEngine(model: model)
        watch = WatchBridge(model: model, player: player, music: music)
        player.onActivate = { [weak music] in music?.deactivate() }
        music.onActivate = { [weak player] in player?.deactivate() }
        player.onError = { [weak model] message in model?.errorMessage = message }
        model.onMarkBook = { [weak player] id in if player?.book?.id == id { player?.stop() } }
        model.onLeaveServer = { [weak player, weak music] in
            player?.stop()
            music?.stop()
        }
        // Keep the music queue in step across devices through iCloud.
        model.cloud.attachQueue(
            export: { [weak music] in MainActor.assumeIsolated { music?.exportQueue() } },
            merge: { [weak music] data in MainActor.assumeIsolated { music?.mergeQueue(data) } }
        )
        music.onQueueChange = { [weak model] in model?.cloud.queueDidChange() }
        player.reconnect = { [weak model] in await model?.recoverConnection() }
        model.onServerChange = { [weak player, weak music, weak model] server in
            player?.adopt(server)
            music?.serverMoved()
            model?.downloads.serverMoved()
        }
        player.onBookEnded = { [weak self] book in self?.bookEnded(book) ?? false }
        player.onNearEnd = { [weak model] book in model?.downloadNext(after: book) }
        player.onPaused = { [weak model] in model?.cloud.pushSoon() }
        // Leaving home or coming back: find the server's best address before the buffered audio runs out.
        NetworkMonitor.shared.onRouteChange = { [weak model] in Task { await model?.reconnectIfNeeded() } }
        // Also when the watch launches the app in the background, so before any screen exists.
        watch.ensureReady = { [weak self] in await self?.ensureReady() ?? false }
        watch.start()
    }

    /// A book played to its end. Returns true when the next one of the series follows.
    private func bookEnded(_ book: Book) -> Bool {
        let next = UserDefaults.standard.bool(forKey: AppModel.playNextKey) ? model.nextInSeries(after: book) : nil
        model.removeIfFinished(book)
        guard let next else { return false }
        Task { await player.start(next, model: model, keepingSleepTimer: true) }
        return true
    }

    /// Opens the page of a book found with the iPhone's search.
    func show(bookID: String) async {
        guard await ensureReady() else { return }
        if model.mode == .music { model.setMode(.audiobooks) }
        model.requestedBookID = bookID
    }

    /// Safe to call repeatedly; the work isn't tied to any view's lifetime.
    func start() {
        guard !started else { return }
        started = true
        Task { await model.bootstrap() }
    }

    /// The widget's play button: plays, or pauses what is already playing.
    func playFromWidget(_ id: String) async {
        if player.book?.id == id { player.togglePlayPause(); return }
        guard await ensureReady(), let book = model.book(id) else { return }
        await player.start(book, model: model)
        // The system lets go of the app once this returns, so wait for the sound.
        for _ in 0..<50 where player.isBuffering && player.isPlaying { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// Handles `epilogue://play/<book id>` links from widgets.
    func open(_ url: URL) async {
        guard url.scheme == "epilogue", url.host == "play" else { return }
        let id = url.pathComponents.dropFirst().first ?? ""
        guard await ensureReady(), let book = model.book(id) else { return }
        await player.start(book, model: model)
    }

    /// Waits until the library has loaded (used when an intent launches the app in the background).
    func ensureReady(timeout: TimeInterval = 15) async -> Bool {
        start()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if model.phase == .ready, !model.books.isEmpty { return true }
            if model.phase == .signedOut { return false }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return model.phase == .ready && !model.books.isEmpty
    }
}

extension View {
    /// Shows what went wrong. The full player covers the rest of the app, so it needs one of its own:
    /// whichever of the two is on top is the active one.
    func errorAlert(isActive: Bool) -> some View { modifier(ErrorAlert(isActive: isActive)) }
}

private struct ErrorAlert: ViewModifier {
    let isActive: Bool
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.alert(
            "Something went wrong",
            isPresented: Binding(
                get: { isActive && model.errorMessage != nil },
                set: { if !$0, isActive { model.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch model.phase {
            case .launching:
                ZStack {
                    BrandBackground()
                    ProgressView().controlSize(.large)
                }
            case .signedOut:
                SignInView()
            case .choosingServer:
                NavigationStack { ServerPickerView() }
            case .choosingLibrary:
                NavigationStack { LibraryPickerView() }
            case .ready:
                if model.mode == .music { MusicTabView() } else { MainTabView() }
            }
        }
        // Text without a style of its own; nil keeps Apple's font.
        .environment(\.font, TypefaceSetting.shared.choice.isForAllText ? Font.ui(.body) : nil)
        .animation(.smooth, value: model.phase)
        .errorAlert(isActive: !model.isPlayerOpen)
        .onChange(of: scenePhase) { _, newPhase in
            guard model.phase == .ready else { return }
            if newPhase == .background {
                model.stats.flush()
                model.cloud.pushSoon()
                AppFiles.flush()
                model.updateWidgets()
            }
            guard newPhase == .active else { return }
            Task {
                await model.reconnectIfNeeded()
                await model.refresh(force: false)
                if model.mode == .music { await model.music.refresh(force: false) }
            }
        }
    }
}
