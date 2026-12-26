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
            .fullPlayer($presented) { player in player.navigationTransition(.zoom(sourceID: "player", in: transition)) }
    }
}

/// The full-screen players. They cover the rest of the app, so they show its error messages while they're open.
struct FullPlayer<Styled: View>: ViewModifier {
    @Binding var presented: PlayerKind?
    @ViewBuilder let style: (AnyView) -> Styled
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $presented, onDismiss: { model.isPlayerOpen = false }) { kind in
                style(kind == .book ? AnyView(PlayerView()) : AnyView(MusicPlayerView()))
                    .errorAlert(isActive: true)
                    .onAppear { model.isPlayerOpen = true }
            }
            // A book found with the iPhone's search opens on its own page.
            .onChange(of: model.requestedBookID) { if model.requestedBookID != nil { presented = nil } }
    }
}

extension View {
    func fullPlayer<Styled: View>(_ presented: Binding<PlayerKind?>, @ViewBuilder style: @escaping (AnyView) -> Styled) -> some View {
        modifier(FullPlayer(presented: presented, style: style))
    }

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
