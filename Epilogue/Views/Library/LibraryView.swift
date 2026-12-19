import SwiftUI

enum LibrarySort: String, CaseIterable, Identifiable {
    case title = "Title", author = "Author", added = "Recently Added", played = "Recently Played", released = "Release Date"
    var id: String { rawValue }
}

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all = "All", inProgress = "In Progress", unplayed = "Not Started", finished = "Finished", downloaded = "Downloaded"
    var id: String { rawValue }
}

enum LibraryLayout: String {
    case grid, list
}

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("library.sort") private var sort: LibrarySort = .title
    @AppStorage("library.filter") private var filter: LibraryFilter = .all
    @AppStorage("library.layout") private var layout: LibraryLayout = .grid

    var body: some View {
        Group {
            if layout == .grid {
                ScrollView {
                    BookGrid(books: visibleBooks).padding(.vertical)
                }
            } else {
                List(visibleBooks) { book in
                    NavigationLink(value: Route.book(book.id)) { BookRow(book: book) }
                        .bookContextMenu(book)
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Layout", selection: $layout) {
                        Label("Grid", systemImage: "square.grid.2x2").tag(LibraryLayout.grid)
                        Label("List", systemImage: "list.bullet").tag(LibraryLayout.list)
                    }
                    Picker("Sort", selection: $sort) {
                        ForEach(LibrarySort.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Show", selection: $filter) {
                        ForEach(LibraryFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                }
            }
        }
        .refreshable { await model.refresh() }
    }

    private var visibleBooks: [Book] {
        let filtered = model.books.filter { book in
            let fraction = model.progressFraction(book)
            switch filter {
            case .all: return true
            case .inProgress: return fraction > 0 && fraction < 0.995
            case .unplayed: return fraction == 0
            case .finished: return fraction >= 0.995
            case .downloaded: return model.downloads.state(for: model.key(book.id)) == .downloaded
            }
        }
        switch sort {
        case .title:
            return filtered
        case .author:
            return filtered.sorted {
                $0.author == $1.author ? AppModel.seriesOrder($0, $1)
                    : $0.author.localizedStandardCompare($1.author) == .orderedAscending
            }
        case .added:
            return filtered.sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }
        case .played:
            return filtered.sorted { (model.lastPlayed($0) ?? .distantPast) > (model.lastPlayed($1) ?? .distantPast) }
        case .released:
            return filtered.sorted { ($0.releaseDate ?? "") > ($1.releaseDate ?? "") }
        }
    }
}

enum BookFilter: Hashable {
    case collection(String), genre(String), narrator(String)
}

struct FilteredBooksView: View {
    let title: String
    let filter: BookFilter
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if case .genre("") = filter {
                List(model.genres, id: \.self) { genre in
                    NavigationLink(value: Route.genre(genre)) {
                        HStack {
                            Text(genre)
                            Spacer()
                            Text("\(model.books.filter { $0.genres.contains(genre) }.count)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .navigationTitle("Genres")
            } else {
                ScrollView {
                    BookGrid(books: books).padding(.vertical)
                }
                .navigationTitle(title)
            }
        }
    }

    private var books: [Book] {
        switch filter {
        case .collection(let name): return model.books.filter { $0.collections.contains(name) }.sorted(by: AppModel.seriesOrder)
        case .genre(let name): return model.books.filter { $0.genres.contains(name) }
        case .narrator(let name): return model.books.filter { $0.narrators.contains(name) }
        }
    }
}
