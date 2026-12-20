import SwiftUI

@main
struct EpilogueTVApp: App {
    @State private var model = TVModel()
    @State private var player = TVPlayer()

    var body: some Scene {
        WindowGroup {
            TVRootView()
                .environment(model)
                .environment(player)
                .task { await model.bootstrap() }
        }
    }
}
