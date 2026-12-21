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
            .modifier(MiniPlayerAccessory(enabled: music.current != nil || player.book != nil || model.continueListening.first != nil) {
                if music.current != nil, music.isActive || (model.mode == .music && !player.isActive) {
                    MusicMiniPlayer { presented = .music }
                        .matchedTransitionSource(id: "player", in: transition)
                } else {
                    MiniPlayerView { presented = .book }
                        .matchedTransitionSource(id: "player", in: transition)
                }
            })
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

/// The bottom bar; hidden when nothing is loaded on iOS 26.1+ (26.0 always shows it).
struct MiniPlayerAccessory<Accessory: View>: ViewModifier {
    let enabled: Bool
    @ViewBuilder let accessory: () -> Accessory

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: enabled, content: accessory)
        } else {
            content.tabViewBottomAccessory(content: accessory)
        }
    }
}
