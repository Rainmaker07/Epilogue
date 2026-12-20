import SwiftUI

enum PlayerKind: String, Identifiable {
    case book, music
    var id: String { rawValue }
}

/// The bottom mini player and full-screen players, shared by the audiobook and music tab bars.
struct PlayerChrome: ViewModifier {
    @Environment(MusicEngine.self) private var music
    @Environment(AppModel.self) private var model
    @Environment(PlayerEngine.self) private var player
    @State private var presented: PlayerKind?
    @Namespace private var transition

    func body(content: Content) -> some View {
        content
            .tabBarMinimizeBehavior(.onScrollDown)
            .tabViewBottomAccessory(isEnabled: music.current != nil || player.book != nil) {
                if music.current != nil, music.isActive || (model.mode == .music && !player.isActive) {
                    MusicMiniPlayer { presented = .music }
                        .matchedTransitionSource(id: "player", in: transition)
                } else {
                    MiniPlayerView { presented = .book }
                        .matchedTransitionSource(id: "player", in: transition)
                }
            }
            .fullScreenCover(item: $presented) { kind in
                switch kind {
                case .book:
                    PlayerView().navigationTransition(.zoom(sourceID: "player", in: transition))
                case .music:
                    MusicPlayerView().navigationTransition(.zoom(sourceID: "player", in: transition))
                }
            }
    }
}

extension View {
    func playerChrome() -> some View { modifier(PlayerChrome()) }
}
