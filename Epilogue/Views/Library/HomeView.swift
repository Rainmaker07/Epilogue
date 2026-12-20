import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var showSettings = false
    @State private var showStats = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                OfflineBanner()
                if !model.continueListening.isEmpty {
                    section("Continue Listening") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 14) {
                                ForEach(model.continueListening.prefix(12)) { book in
                                    ContinueCard(book: book)
                                }
                            }
                            .scrollTargetLayout()
                        }
                        .scrollTargetBehavior(.viewAligned)
                        .contentMargins(.horizontal, 20, for: .scrollContent)
                    }
                }

                if !model.recentlyAdded.isEmpty {
                    shelf("Recently Added", books: model.recentlyAdded)
                }

                if !model.downloadedBooks.isEmpty {
                    shelf("Downloaded", books: model.downloadedBooks)
                }

                if !model.collections.isEmpty {
                    section("Collections") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(model.collections, id: \.self) { name in
                                    NavigationLink(value: Route.collection(name)) {
                                        Label(name, systemImage: "rectangle.stack")
                                            .font(.subheadline.weight(.medium))
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 9)
                                            .glassEffect(.regular.interactive(), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .contentMargins(.horizontal, 20, for: .scrollContent)
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .navigationTitle("Listen Now")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showStats = true } label: { Image(systemName: "chart.bar.xaxis") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { model.setMode(.music) } label: { Image(systemName: "music.note") }
                    .accessibilityLabel("Switch to Music")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showStats) {
            NavigationStack {
                StatsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { showStats = false } }
                    }
            }
        }
        .refreshable { await model.refresh() }
        .overlay {
            if model.books.isEmpty {
                if model.isRefreshing {
                    ProgressView("Loading your library…")
                } else {
                    ContentUnavailableView(
                        "Your shelf is empty",
                        systemImage: "books.vertical",
                        description: Text("Add audiobooks to your Plex library, then pull to refresh.")
                    )
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(.title2, design: .serif).weight(.bold))
                .padding(.horizontal, 20)
            content()
        }
    }

    private func shelf(_ title: String, books: [Book]) -> some View {
        section(title) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(books) { book in
                        NavigationLink(value: Route.book(book.id)) {
                            BookTile(book: book).frame(width: 140)
                        }
                        .buttonStyle(.plain)
                        .bookContextMenu(book)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, 20, for: .scrollContent)
        }
    }
}

struct ContinueCard: View {
    let book: Book
    @Environment(AppModel.self) private var model
    @Environment(PlayerEngine.self) private var player

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            NavigationLink(value: Route.book(book.id)) {
                HStack(spacing: 14) {
                    CoverView(url: model.imageURL(book.thumb, size: 300), title: book.title, cornerRadius: 8)
                        .frame(width: 104, height: 104)
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(book.title)
                            .font(.system(.headline, design: .serif))
                            .lineLimit(2)
                        Text(book.author)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        ProgressView(value: model.progressFraction(book))
                            .tint(.white)
                        Text(remainingText)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    .padding(.trailing, 44)
                    Spacer(minLength: 0)
                }
                .padding(14)
                .frame(width: 330, height: 132)
                .background {
                    ArtworkBackdrop(url: model.imageURL(book.thumb, size: 300), dim: 0.35)
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .bookContextMenu(book)

            Button {
                Task {
                    if player.book?.id == book.id {
                        player.togglePlayPause()
                    } else {
                        await player.start(book, model: model)
                    }
                }
            } label: {
                Image(systemName: player.book?.id == book.id && player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .padding(12)
        }
    }

    private var remainingText: String {
        if let remaining = model.remainingTime(book) { return "\(TimeFormat.duration(remaining)) left" }
        let percent = Int(model.progressFraction(book) * 100)
        return percent > 0 ? "\(percent)% complete" : "Started"
    }
}
