import SwiftUI

/// The full list behind a Home section ("Continue Listening", "Recently Added", …).
struct HomeListView: View {
    let section: HomeSection
    @Environment(AppModel.self) private var model

    var body: some View {
        let books = model.books(for: section)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text(books.count == 1 ? "1 book" : "\(books.count) books")
                    .font(.display(.headline, .semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                Divider().padding(.horizontal, 20)
                ForEach(books) { book in
                    HomeListRow(book: book)
                    Divider().padding(.leading, 140).padding(.trailing, 20)
                }
            }
        }
        .navigationTitle(section.title)
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if books.isEmpty {
                ContentUnavailableView(section.title, systemImage: "books.vertical", description: Text("Nothing here yet."))
            }
        }
    }
}

struct HomeListRow: View {
    let book: Book
    @Environment(AppModel.self) private var model
    @Environment(PlayerEngine.self) private var player

    var body: some View {
        NavigationLink(value: Route.book(book.id)) {
            HStack(alignment: .top, spacing: 18) {
                CoverView(url: model.imageURL(book.thumb, size: 400), title: book.title, cornerRadius: 8)
                    .frame(width: 100, height: 100)
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                VStack(alignment: .leading, spacing: 5) {
                    Text([book.author, book.year.map(String.init)].compactMap { $0 }.joined(separator: " • "))
                        .font(.ui(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                    Text(book.title).font(.ui(.title3, .medium)).lineLimit(2).multilineTextAlignment(.leading)
                    if !book.narrators.isEmpty {
                        Text("Narrated by \(book.narrators.joined(separator: ", "))")
                            .font(.ui(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    HStack {
                        playPill
                        Spacer()
                        if model.downloads.state(for: model.key(book.id)) == .downloaded {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.ui(.title)).foregroundStyle(.white, .green)
                        }
                    }
                    .padding(.top, 2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.ui(.footnote, .semibold)).foregroundStyle(.tertiary)
                    .padding(.top, 36)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .bookContextMenu(book)
    }

    private var playPill: some View {
        let fraction = model.progressFraction(book)
        let started = fraction > 0 && fraction < 0.995
        let remaining = model.remainingTime(book) ?? book.duration.map { $0 * (1 - fraction) }
        return Button {
            Task {
                if player.book?.id == book.id { player.togglePlayPause() } else { await player.start(book, model: model) }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: player.book?.id == book.id && player.isPlaying ? "pause.fill" : "play.fill")
                if started {
                    ProgressView(value: fraction).frame(width: 70).tint(.accentColor)
                }
                Text(TimeFormat.duration(remaining ?? 0)).font(.ui(.headline)).monospacedDigit()
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Capsule().fill(Color.secondary.opacity(0.14)))
        }
        .buttonStyle(.plain)
    }
}
