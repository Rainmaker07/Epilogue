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
                    model.onSignOut = { [player] in player.forgetReports() }
                    model.sendMark = { [player] book, finished in player.mark(book, finished: finished) }
                    model.isDelivered = { [player] book in player.isDelivered(book) }
                    player.onBookEnded = { [model, player] id in
                        guard UserDefaults.standard.bool(forKey: TVPlayer.playNextKey), let server = model.server,
                              let next = model.nextInSeries(after: id) else { return false }
                        Task { await player.startBook(next, server: server) }
                        return true
                    }
                    player.onBookProgress = { [model] book, fraction in model.notePlayback(bookID: book, fraction: fraction) }
                    player.reconnect = { [model] in await model.recoverConnection() }
                    model.onServerChange = { [player] server in player.adopt(server) }
                    NetworkMonitor.shared.onRouteChange = { [model, player] in
                        Task {
                            await model.reconnect()
                            player.deliverReports()
                        }
                    }
                    await model.bootstrap()
                    if let server = model.server { player.serve(server) }
                }
        }
    }
}
