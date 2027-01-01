import SwiftUI

enum AppTab: Hashable {
    case home, library, authors, series, settings
}

/// Tabs on the iPhone; on the iPad (when it has the room) a menu, the page and the player side by side.
struct MainTabView: View {
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .pad, width == .regular { PadMainView() } else { PhoneTabView() }
    }
}

private struct PhoneTabView: View {
    @Environment(AppModel.self) private var model
    @State private var tab: AppTab = .home
    @State private var homePath = NavigationPath()

    var body: some View {
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house", value: AppTab.home) {
                NavigationStack(path: $homePath) { HomeView().withRoutes() }
            }
            Tab("Books", systemImage: "books.vertical", value: AppTab.library) {
                NavigationStack { LibraryView().withRoutes() }
            }
            Tab("Authors", systemImage: "person.2", value: AppTab.authors) {
                NavigationStack { AuthorsView().withRoutes() }
            }
            Tab("Series", systemImage: "square.stack.3d.up", value: AppTab.series) {
                NavigationStack { SeriesListView().withRoutes() }
            }
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                SettingsView(embedded: true)
            }
        }
        .playerChrome()
        // A book found with the iPhone's search.
        .onChange(of: model.requestedBookID, initial: true) {
            guard let id = model.requestedBookID else { return }
            model.requestedBookID = nil
            tab = .home
            homePath = NavigationPath([Route.book(id)])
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
                LongTitle(text: book.title)
                    .font(.ui(.subheadline, .semibold))
                Text(book.author)
                    .font(.ui(.caption))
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
            if model.downloads.isDownloaded(model.key(book.id)) {
                Image(systemName: "arrow.down.circle.fill")
            }
            if model.isFinished(book) {
                Image(systemName: "checkmark.circle.fill")
            }
        }
        .font(.ui(.callout))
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
                    .font(.display(.title3, .semibold))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 28)
            }
            CoverView(url: model.imageURL(book.thumb, size: 200), title: book.title, cornerRadius: 6)
                .frame(width: 60, height: 60)
            VStack(alignment: .leading, spacing: 3) {
                Text(book.title).font(.ui(.headline)).lineLimit(2)
                Text(book.author).font(.ui(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                let fraction = model.progressFraction(book)
                if fraction > 0, fraction < 0.995 {
                    ProgressView(value: fraction).tint(.accentColor)
                } else if model.isFinished(book) {
                    Label("Finished", systemImage: "checkmark").font(.ui(.caption)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct BookGrid: View {
    let books: [Book]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 18, alignment: .top)], spacing: 24) {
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
    @State private var confirmRemoval = false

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
                Button(role: .destructive) { confirmRemoval = true } label: {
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
            Button { model.home.toggleReadingList(model.key(book.id)) } label: {
                Label(model.home.isInReadingList(model.key(book.id)) ? "Remove from Reading List" : "Add to Reading List",
                      systemImage: model.home.isInReadingList(model.key(book.id)) ? "bookmark.slash" : "bookmark")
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
        .confirmationDialog("Remove this download?", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("Remove Download", role: .destructive) { model.downloads.remove(model.key(book.id)) }
        }
    }
}

extension View {
    func bookContextMenu(_ book: Book) -> some View {
        modifier(BookContextMenu(book: book))
    }
}
