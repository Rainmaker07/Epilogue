import SwiftUI

enum AppTab: Hashable {
    case home, library, authors, series, search
}

struct MainTabView: View {
    @Environment(PlayerEngine.self) private var player
    @State private var tab: AppTab = .home
    @State private var showPlayer = false
    @Namespace private var playerTransition

    var body: some View {
        TabView(selection: $tab) {
            Tab("Listen Now", systemImage: "play.square.stack", value: AppTab.home) {
                NavigationStack { HomeView().withRoutes() }
            }
            Tab("Library", systemImage: "books.vertical", value: AppTab.library) {
                NavigationStack { LibraryView().withRoutes() }
            }
            Tab("Authors", systemImage: "person.2", value: AppTab.authors) {
                NavigationStack { AuthorsView().withRoutes() }
            }
            Tab("Series", systemImage: "square.stack.3d.up", value: AppTab.series) {
                NavigationStack { SeriesListView().withRoutes() }
            }
            Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                NavigationStack { SearchView().withRoutes() }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            MiniPlayerView { showPlayer = true }
                .matchedTransitionSource(id: "player", in: playerTransition)
        }
        .fullScreenCover(isPresented: $showPlayer) {
            PlayerView()
                .navigationTransition(.zoom(sourceID: "player", in: playerTransition))
        }
    }
}

// MARK: - Book tiles

struct BookTile: View {
    let book: Book
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CoverView(url: model.imageURL(book.thumb), title: book.title)
                .overlay(alignment: .bottom) { progressOverlay }
                .overlay(alignment: .topTrailing) { badges }
                .shadow(color: .black.opacity(0.22), radius: 10, y: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(book.author)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var progressOverlay: some View {
        let fraction = model.progressFraction(book)
        if fraction > 0, fraction < 0.995 {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.black.opacity(0.45))
                    Capsule().fill(Color.accentColor).frame(width: proxy.size.width * fraction)
                }
            }
            .frame(height: 4)
            .padding(8)
        }
    }

    @ViewBuilder private var badges: some View {
        HStack(spacing: 4) {
            if model.downloads.state(for: model.key(book.id)) == .downloaded {
                Image(systemName: "arrow.down.circle.fill")
            }
            if model.isFinished(book) {
                Image(systemName: "checkmark.circle.fill")
            }
        }
        .font(.callout)
        .foregroundStyle(.white, .black.opacity(0.5))
        .padding(6)
    }
}

struct BookRow: View {
    let book: Book
    var leading: String?
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 14) {
            if let leading {
                Text(leading)
                    .font(.system(.title3, design: .serif).weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 28)
            }
            CoverView(url: model.imageURL(book.thumb, size: 200), title: book.title, cornerRadius: 6)
                .frame(width: 60, height: 60)
            VStack(alignment: .leading, spacing: 3) {
                Text(book.title).font(.headline).lineLimit(2)
                Text(book.author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                let fraction = model.progressFraction(book)
                if fraction > 0, fraction < 0.995 {
                    ProgressView(value: fraction).tint(.accentColor)
                } else if model.isFinished(book) {
                    Label("Finished", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct BookGrid: View {
    let books: [Book]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 18)], spacing: 24) {
            ForEach(books) { book in
                NavigationLink(value: Route.book(book.id)) {
                    BookTile(book: book)
                }
                .buttonStyle(.plain)
                .bookContextMenu(book)
            }
        }
        .padding(.horizontal)
    }
}

struct BookContextMenu: ViewModifier {
    let book: Book
    @Environment(AppModel.self) private var model
    @Environment(PlayerEngine.self) private var player

    func body(content: Content) -> some View {
        content.contextMenu {
            Button {
                Task { await player.start(book, model: model) }
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            let key = model.key(book.id)
            switch model.downloads.state(for: key) {
            case .downloaded:
                Button(role: .destructive) { model.downloads.remove(key) } label: {
                    Label("Remove Download", systemImage: "trash")
                }
            case .downloading:
                Button { model.downloads.cancel(key) } label: {
                    Label("Cancel Download", systemImage: "xmark.circle")
                }
            default:
                Button { Task { await model.downloads.download(book, model: model) } } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
            }
            if model.isFinished(book) {
                Button { Task { await model.setFinished(book, finished: false) } } label: {
                    Label("Mark as Unplayed", systemImage: "arrow.uturn.backward")
                }
            } else {
                Button { Task { await model.setFinished(book, finished: true) } } label: {
                    Label("Mark as Finished", systemImage: "checkmark.circle")
                }
            }
        }
    }
}

extension View {
    func bookContextMenu(_ book: Book) -> some View {
        modifier(BookContextMenu(book: book))
    }
}
