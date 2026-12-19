import SwiftUI

struct AuthorsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List(model.authors) { author in
            NavigationLink(value: Route.author(author.id)) {
                HStack(spacing: 14) {
                    AuthorAvatar(url: model.imageURL(author.thumb, size: 160), name: author.name, size: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(author.name).font(.headline)
                        let count = model.books(byAuthor: author.id).count
                        Text(count == 1 ? "1 book" : "\(count) books")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .listStyle(.plain)
        .navigationTitle("Authors")
        .refreshable { await model.refresh() }
    }
}

struct AuthorDetailView: View {
    let authorID: String
    @Environment(AppModel.self) private var model
    @State private var showEditor = false
    @State private var bioExpanded = false

    var body: some View {
        if let author = model.author(authorID) {
            ScrollView {
                VStack(spacing: 22) {
                    AuthorAvatar(url: model.imageURL(author.thumb, size: 400), name: author.name, size: 150)
                        .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
                        .padding(.top, 8)
                    Text(author.name)
                        .font(.system(.largeTitle, design: .serif).weight(.bold))
                        .multilineTextAlignment(.center)
                    if let bio = author.summary.nonEmpty {
                        Text(bio)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .lineLimit(bioExpanded ? nil : 4)
                            .onTapGesture { withAnimation { bioExpanded.toggle() } }
                            .padding(.horizontal)
                    }
                    BookGrid(books: model.books(byAuthor: author.id))
                }
                .padding(.bottom, 24)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Edit") { showEditor = true }
                }
            }
            .sheet(isPresented: $showEditor) { AuthorEditorView(author: author) }
        } else {
            ContentUnavailableView("Author not found", systemImage: "person.crop.circle.badge.questionmark")
        }
    }
}

struct SeriesListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List(model.series) { group in
            NavigationLink(value: Route.series(group.name)) {
                HStack(spacing: 16) {
                    StackedCovers(books: group.books)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.name).font(.headline)
                        Text(group.books.count == 1 ? "1 book" : "\(group.books.count) books")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let author = group.books.first?.author {
                            Text(author).font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .listStyle(.plain)
        .navigationTitle("Series")
        .overlay {
            if model.series.isEmpty {
                ContentUnavailableView(
                    "No series yet",
                    systemImage: "square.stack.3d.up",
                    description: Text("Add a series name to a book in its editor, or put books in a Plex collection.")
                )
            }
        }
    }
}

struct StackedCovers: View {
    let books: [Book]
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            ForEach(Array(books.prefix(3).enumerated().reversed()), id: \.element.id) { index, book in
                CoverView(url: model.imageURL(book.thumb, size: 200), title: book.title, cornerRadius: 6)
                    .frame(width: 58, height: 58)
                    .shadow(color: .black.opacity(0.25), radius: 3, y: 2)
                    .offset(x: CGFloat(index) * 9)
                    .scaleEffect(1 - CGFloat(index) * 0.08)
            }
        }
        .frame(width: 80, height: 64, alignment: .leading)
    }
}

struct SeriesDetailView: View {
    let name: String
    @Environment(AppModel.self) private var model

    var body: some View {
        if let group = model.series(named: name) {
            List(group.books) { book in
                NavigationLink(value: Route.book(book.id)) {
                    BookRow(book: book, leading: book.seriesIndex ?? "–")
                }
                .bookContextMenu(book)
            }
            .listStyle(.plain)
            .navigationTitle(name)
        } else {
            ContentUnavailableView("Series not found", systemImage: "square.stack.3d.up.slash")
        }
    }
}

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    var body: some View {
        List {
            if query.nonEmpty == nil {
                Section("Browse") {
                    NavigationLink(value: Route.genre("")) { Label("Genres", systemImage: "theatermasks") }
                    ForEach(model.collections, id: \.self) { name in
                        NavigationLink(value: Route.collection(name)) { Label(name, systemImage: "rectangle.stack") }
                    }
                }
                if !model.narrators.isEmpty {
                    Section("Narrators") {
                        ForEach(model.narrators, id: \.self) { name in
                            NavigationLink(value: Route.narrator(name)) { Label(name, systemImage: "mic") }
                        }
                    }
                }
            } else {
                if !bookResults.isEmpty {
                    Section("Books") {
                        ForEach(bookResults) { book in
                            NavigationLink(value: Route.book(book.id)) { BookRow(book: book) }
                        }
                    }
                }
                if !authorResults.isEmpty {
                    Section("Authors") {
                        ForEach(authorResults) { author in
                            NavigationLink(value: Route.author(author.id)) {
                                HStack(spacing: 12) {
                                    AuthorAvatar(url: model.imageURL(author.thumb, size: 120), name: author.name, size: 40)
                                    Text(author.name)
                                }
                            }
                        }
                    }
                }
                if !seriesResults.isEmpty {
                    Section("Series") {
                        ForEach(seriesResults) { group in
                            NavigationLink(value: Route.series(group.name)) { Label(group.name, systemImage: "square.stack.3d.up") }
                        }
                    }
                }
            }
        }
        .navigationTitle("Search")
        .searchable(text: $query, prompt: "Books, authors, narrators, series")
    }

    private func matches(_ text: String?) -> Bool {
        guard let text else { return false }
        return text.localizedStandardContains(query.trimmingCharacters(in: .whitespaces))
    }

    private var bookResults: [Book] {
        model.books.filter { book in
            matches(book.title) || matches(book.author) || matches(book.subtitle) || matches(book.series)
                || book.narrators.contains { matches($0) } || book.tags.contains { matches($0) }
        }
    }

    private var authorResults: [Author] { model.authors.filter { matches($0.name) } }
    private var seriesResults: [SeriesGroup] { model.series.filter { matches($0.name) } }
}
