import SwiftUI

/// The iPad: a menu on the left, pages in the middle, and the book that's playing always in view on the right.
struct PadMainView: View {
    enum Place: String, CaseIterable, Identifiable {
        case home, books, authors, series, downloaded, stats, settings
        var id: String { rawValue }

        var title: String { rawValue.capitalized }

        var symbol: String {
            switch self {
            case .home: return "house"
            case .books: return "books.vertical"
            case .authors: return "person.2"
            case .series: return "square.stack.3d.up"
            case .downloaded: return "arrow.down.circle"
            case .stats: return "chart.bar"
            case .settings: return "gearshape"
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(PlayerEngine.self) private var player
    @Environment(MusicEngine.self) private var music
    @State private var place: Place? = .home
    @State private var path = NavigationPath()
    @State private var presented: PlayerKind?

    var body: some View {
        HStack(spacing: 0) {
            pages
            if player.book != nil, !showsMusic {
                PadPlayerPane { presented = .book }
                    .frame(width: 340)
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.smooth, value: player.book == nil)
        .fullPlayer($presented) { $0 }
        .onChange(of: place) { path = NavigationPath() }
        .onChange(of: model.requestedBookID, initial: true) {
            guard let id = model.requestedBookID else { return }
            model.requestedBookID = nil
            place = .home
            // After the switch to Home, which clears the path.
            Task { path = NavigationPath([Route.book(id)]) }
        }
    }

    private var pages: some View {
        NavigationSplitView {
            List(Place.allCases, selection: $place) { item in
                NavigationLink(value: item) { Label(item.title, systemImage: item.symbol) }
            }
            .navigationTitle("Epilogue")
            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 280)
        } detail: {
            page.safeAreaInset(edge: .bottom) { miniPlayer }
        }
    }

    @ViewBuilder private var page: some View {
        switch place ?? .home {
        case .home: stack { HomeView().withRoutes() }
        case .books: stack { LibraryView().withRoutes() }
        case .authors: stack { AuthorsView().withRoutes() }
        case .series: stack { SeriesListView().withRoutes() }
        case .downloaded: stack { HomeListView(section: .downloaded).withRoutes() }
        case .stats: stack { StatsView() }
        case .settings: SettingsView(embedded: true)
        }
    }

    private func stack<Page: View>(@ViewBuilder _ page: () -> Page) -> some View {
        NavigationStack(path: $path, root: page).id(place)
    }

    private var showsMusic: Bool { music.current != nil && music.isActive }

    /// For music, and for the book to carry on with when nothing is playing.
    @ViewBuilder private var miniPlayer: some View {
        if showsMusic {
            bar { MusicMiniPlayer { presented = .music } }
        } else if player.book == nil, model.continueListening.first != nil {
            bar { MiniPlayerView {} }
        }
    }

    private func bar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.vertical, 8)
            .frame(maxWidth: 520)
            .glassEffect(.regular.interactive(), in: Capsule())
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
    }
}

/// Cover, chapter, controls and the chapter list of the book that's playing.
struct PadPlayerPane: View {
    let onOpen: () -> Void
    @Environment(PlayerEngine.self) private var player
    @Environment(AppModel.self) private var model
    @State private var showChapters = false

    var body: some View {
        if let book = player.book {
            VStack(spacing: 0) {
                CoverView(url: model.imageURL(book.thumb, size: 512), title: book.title, cornerRadius: 12)
                    .frame(width: 160, height: 160)
                    .shadow(color: .black.opacity(0.4), radius: 16, y: 8)
                    .onTapGesture(perform: onOpen)
                    .accessibilityLabel("Open the full player")
                    .accessibilityAddTraits(.isButton)
                PlayerTitles(book: book).padding(.top, 16)
                JumpBackPill().padding(.top, 6)
                PlayerScrubber().padding(.top, 4)
                PlayerTransport(isSmall: true).padding(.top, 10)
                PlayerButtons().padding(.top, 14)
                HStack {
                    Text("Chapters").font(.display(.headline, .bold))
                    Spacer()
                    Button("Bookmarks") { showChapters = true }.font(.ui(.subheadline))
                }
                .padding(.top, 16)
                PlayerChapterList()
                    .padding(.horizontal, -16)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .frame(maxHeight: .infinity)
            .foregroundStyle(.white)
            .background { ArtworkBackdrop(url: model.imageURL(book.thumb, size: 300), dim: 0.5).ignoresSafeArea() }
            .environment(\.colorScheme, .dark)
            .clipped()
            .sheet(isPresented: $showChapters) { ChaptersAndBookmarksView(mode: .bookmarks) }
        }
    }
}
