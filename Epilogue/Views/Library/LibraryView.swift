import SwiftUI

enum LibrarySort: String, CaseIterable, Identifiable {
    case title, author, added, released, played, length
    var id: String { rawValue }

    var label: String {
        switch self {
        case .title: return "By Title"
        case .author: return "By Author"
        case .added: return "By Date Added"
        case .released: return "By Date Released"
        case .played: return "By Date Played"
        case .length: return "By Length"
        }
    }

    var icon: String {
        switch self {
        case .title: return "book"
        case .author: return "person"
        case .added: return "calendar.badge.plus"
        case .released: return "calendar.badge.checkmark"
        case .played: return "play"
        case .length: return "hourglass"
        }
    }

    /// Title and author read A to Z; dates and length start with the newest or longest.
    var groupsByLetter: Bool { self == .title || self == .author }
}

enum LibraryChip: String, CaseIterable, Identifiable {
    case all, unfinished, readingList, downloaded, finished
    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "All"
        case .unfinished: return "Unfinished"
        case .readingList: return "Reading List"
        case .downloaded: return "Downloaded"
        case .finished: return "Finished"
        }
    }

    var icon: String {
        switch self {
        case .all: return "line.3.horizontal.decrease"
        case .unfinished: return "book"
        case .readingList: return "eyeglasses"
        case .downloaded: return "arrow.down.circle"
        case .finished: return "checkmark.circle"
        }
    }
}

enum LibraryLayout: String {
    case grid, list
}

/// The Books tab: filter chips, sorting, and a list (with A–Z index) or grid.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("library.sort2") private var sort: LibrarySort = .title
    @AppStorage("library.reversed") private var reversed = false
    @AppStorage("library.chip") private var chip: LibraryChip = .all
    @AppStorage("library.layout") private var layout: LibraryLayout = .list
    @State private var genre: String?
    @State private var query = ""
    @State private var indexHeight: CGFloat = 0
    @State private var indexLetter: String?

    var body: some View {
        let books = visibleBooks
        let letterGroups = sort.groupsByLetter && layout == .list ? groups(books) : []
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                    chips
                    Text(books.count == 1 ? "1 book" : "\(books.count) books")
                        .font(.display(.headline, .semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    Divider().padding(.horizontal, 20)

                    if layout == .grid {
                        BookGrid(books: books).padding(.vertical)
                    } else if sort.groupsByLetter {
                        ForEach(letterGroups, id: \.letter) { group in
                            Text(group.letter)
                                .font(.display(.title2, .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 20)
                                .padding(.top, 22)
                                .id("letter-\(group.letter)")
                            ForEach(group.books) { book in
                                HomeListRow(book: book)
                                Divider().padding(.leading, 140).padding(.trailing, 20)
                            }
                        }
                    } else {
                        ForEach(books) { book in
                            HomeListRow(book: book)
                            Divider().padding(.leading, 140).padding(.trailing, 20)
                        }
                    }
                }
            }
            .overlay(alignment: .trailing) {
                if !letterGroups.isEmpty { letterIndex(letterGroups.map(\.letter), proxy: proxy) }
            }
        }
        .navigationTitle("Books")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { ModePill(mode: .audiobooks) }
            ToolbarItem(placement: .topBarTrailing) { sortMenu }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search title, author, narrator")
        .refreshable { await model.refresh() }
        .overlay {
            if books.isEmpty {
                if model.books.isEmpty, model.isRefreshing {
                    ProgressView("Loading your library…")
                } else if model.books.isEmpty {
                    ContentUnavailableView("No books", systemImage: "books.vertical",
                                           description: Text("Add audiobooks to your Plex library, then pull to refresh."))
                } else if let text = query.trimmingCharacters(in: .whitespaces).nonEmpty {
                    ContentUnavailableView.search(text: text)
                } else {
                    ContentUnavailableView("No books", systemImage: "books.vertical",
                                           description: Text("Nothing matches these filters."))
                }
            }
        }
    }

    // MARK: Controls

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(LibraryChip.allCases) { option in
                    Button { chip = option } label: {
                        chipLabel(option.label, icon: option.icon, selected: chip == option)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chip == option ? .isSelected : [])
                }
                Menu {
                    Button { genre = nil } label: {
                        Label("Any Genre", systemImage: genre == nil ? "checkmark" : "tag")
                    }
                    Divider()
                    ForEach(model.genres, id: \.self) { name in
                        Button { genre = name } label: {
                            Label(name, systemImage: genre == name ? "checkmark" : "tag")
                        }
                    }
                } label: {
                    chipLabel(genre ?? "Genre", icon: "tag", selected: genre != nil)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    private func chipLabel(_ title: String, icon: String, selected: Bool) -> some View {
        Label(title, systemImage: icon)
            .font(.ui(.subheadline, .medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(Capsule().fill(selected ? Color.accentColor : Color.clear))
            .glassEffect(selected ? .regular.tint(.accentColor) : .regular, in: Capsule())
    }

    private var sortMenu: some View {
        Menu {
            Picker("Layout", selection: $layout) {
                Label("List", systemImage: "list.bullet").tag(LibraryLayout.list)
                Label("Grid", systemImage: "square.grid.2x2").tag(LibraryLayout.grid)
            }
            .pickerStyle(.inline)
            Section {
                ForEach(LibrarySort.allCases) { option in
                    Button {
                        if sort == option { reversed.toggle() } else { sort = option; reversed = false }
                    } label: {
                        Label(option.label, systemImage: sort == option ? "checkmark" : option.icon)
                    }
                }
            } footer: {
                Text("Choose the same option again to reverse the order.")
            }
        } label: {
            Image(systemName: reversed ? "arrow.up.arrow.down" : "text.line.first.and.arrowtriangle.forward")
        }
        .accessibilityLabel("Sort and layout")
    }

    private func letterIndex(_ letters: [String], proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 2) {
            ForEach(letters, id: \.self) { letter in
                Text(letter).font(.ui(.caption, .bold)).foregroundStyle(Color.accentColor)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { indexHeight = $0 }
        .padding(.trailing, 4)
        .contentShape(Rectangle())
        .accessibilityHidden(true)      // VoiceOver has its own ways through a list
        .gesture(
            DragGesture(minimumDistance: 0).onChanged { value in
                guard !letters.isEmpty, indexHeight > 0 else { return }
                let row = Int(value.location.y / indexHeight * CGFloat(letters.count))
                let letter = letters[min(max(row, 0), letters.count - 1)]
                guard letter != indexLetter else { return }
                indexLetter = letter
                proxy.scrollTo("letter-\(letter)", anchor: .top)
            }
            .onEnded { _ in indexLetter = nil }
        )
    }

    // MARK: Data

    private func authorKey(_ book: Book) -> String {
        let words = book.author.split(separator: " ").map(String.init)
        guard let last = words.last else { return book.author }
        return ([last] + words.dropLast()).joined(separator: " ")
    }

    private func letter(of text: String) -> String {
        guard let first = text.trimmingCharacters(in: .whitespaces).first else { return "#" }
        let folded = String(first).folding(options: .diacriticInsensitive, locale: .current).uppercased()
        return folded.first?.isLetter == true ? folded : "#"
    }

    private func groups(_ books: [Book]) -> [(letter: String, books: [Book])] {
        var order: [String] = []
        var buckets: [String: [Book]] = [:]
        for book in books {
            let key = letter(of: sort == .author ? authorKey(book) : book.sortTitle)
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(book)
        }
        return order.map { ($0, buckets[$0] ?? []) }
    }

    private var visibleBooks: [Book] {
        // Progress is only read when the filter needs it: it changes all the time while a book plays.
        let text = query.trimmingCharacters(in: .whitespaces)
        let filtered = genre == nil && chip == .all && text.isEmpty ? model.books : model.books.filter { book in
            if !text.isEmpty, !book.matches(text) { return false }
            if let genre, !book.genres.contains(genre) { return false }
            switch chip {
            case .all: return true
            case .unfinished: return !model.isFinished(book)
            case .readingList: return model.home.isInReadingList(model.key(book.id))
            case .downloaded: return model.downloads.isDownloaded(model.key(book.id))
            case .finished: return model.isFinished(book)
            }
        }
        var sorted: [Book]
        switch sort {
        case .title:
            sorted = filtered       // the library is kept in this order
        case .author:
            // Last names are worked out once per author, not again for every comparison.
            let byAuthor = Dictionary(grouping: filtered, by: authorKey)
            sorted = byAuthor.keys
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .flatMap { (byAuthor[$0] ?? []).sorted(by: AppModel.seriesOrder) }
        case .added:
            sorted = filtered.sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }
        case .released:
            sorted = filtered.sorted { ($0.releaseDate ?? "") > ($1.releaseDate ?? "") }
        case .played:
            sorted = filtered.sorted { (model.lastPlayed($0) ?? .distantPast) > (model.lastPlayed($1) ?? .distantPast) }
        case .length:
            sorted = filtered.sorted { ($0.duration ?? 0) > ($1.duration ?? 0) }
        }
        return reversed ? sorted.reversed() : sorted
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
        ScrollView {
            BookGrid(books: books).padding(.vertical)
        }
        .navigationTitle(title)
    }

    private var books: [Book] {
        switch filter {
        case .collection(let name): return model.books.filter { $0.collections.contains(name) }.sorted(by: AppModel.seriesOrder)
        case .genre(let name): return model.books.filter { $0.genres.contains(name) }
        case .narrator(let name): return model.books.filter { $0.narrators.contains(name) }
        }
    }
}
