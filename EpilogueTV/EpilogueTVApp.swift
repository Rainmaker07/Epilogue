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
                .task {
                    model.onLeaveServer = { [player] in player.stop() }
                    player.onBookProgress = { [model] book, fraction in model.notePlayback(bookID: book, fraction: fraction) }
                    await model.bootstrap()
                }
        }
    }
}
