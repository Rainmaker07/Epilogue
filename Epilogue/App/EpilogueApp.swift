import SwiftUI

@main
struct EpilogueApp: App {
    private let context = AppContext.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(context.model)
                .environment(context.player)
                .tint(Color.accentColor)
                .task { context.start() }
        }
    }
}

/// One shared model and player, also used by Siri and Shortcuts intents.
@MainActor
final class AppContext {
    static let shared = AppContext()
    let model = AppModel()
    let player = PlayerEngine()
    private var started = false

    /// Safe to call repeatedly; the work isn't tied to any view's lifetime.
    func start() {
        guard !started else { return }
        started = true
        Task { await model.bootstrap() }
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
                MainTabView()
            }
        }
        .animation(.smooth, value: model.phase)
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active, model.phase == .ready else { return }
            Task {
                await model.reconnectIfNeeded()
                await model.refresh()
            }
        }
    }
}
