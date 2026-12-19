import SwiftUI

@main
struct EpilogueApp: App {
    @State private var model = AppModel()
    @State private var player = PlayerEngine()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(player)
                .tint(Color.accentColor)
                .task { await model.bootstrap() }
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
