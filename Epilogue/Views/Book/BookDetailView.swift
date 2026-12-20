import SwiftUI

struct BookDetailView: View {
    let bookID: String
    @Environment(AppModel.self) private var model
    @Environment(PlayerEngine.self) private var player
    @State private var tracks: [PlexMetadata] = []
    @State private var fileChapters: [Chapter] = []
    @State private var showEditor = false
    @State private var summaryExpanded = false
    @State private var showAllTracks = false

    var body: some View {
        if let book = model.book(bookID) {
            content(book)
        } else {
            ContentUnavailableView("Book not found", systemImage: "book.closed")
        }
    }

    private func content(_ book: Book) -> some View {
        ScrollView {
            VStack(spacing: 28) {
                header(book)
                actions(book)
                if let summary = book.summary.nonEmpty { about(summary) }
                if tracks.count == 1, fileChapters.count > 1 { chapterList(book) }
                else if !tracks.isEmpty { trackList(book) }
                details(book)
                if let notes = book.overlay.notes?.nonEmpty {
                    sectionCard("Notes") { Text(notes).frame(maxWidth: .infinity, alignment: .leading) }
                }
            }
            .padding(.bottom, 32)
        }
        .background(alignment: .top) {
            CoverView(url: model.imageURL(book.thumb, size: 300), cornerRadius: 0)
                .frame(height: 520)
                .blur(radius: 60)
                .opacity(0.55)
                .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
                .ignoresSafeArea()
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { showEditor = true }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        Task { await player.start(book, model: model, from: 0) }
                    } label: { Label("Play from Beginning", systemImage: "backward.end") }
                    Button { model.home.toggleReadingList(book.id) } label: {
                        Label(model.home.isInReadingList(book.id) ? "Remove from Reading List" : "Add to Reading List",
                              systemImage: model.home.isInReadingList(book.id) ? "bookmark.slash" : "bookmark")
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
                } label: {
                    Image(systemName: "ellipsis")
                }
            }
        }
        .sheet(isPresented: $showEditor, onDismiss: { Task { await loadTracks(book) } }) {
            MetadataEditorView(book: book, tracks: tracks)
        }
        .task(id: book.id) {
            // Saved copy first so the page fills in instantly (and works offline), then refresh.
            await loadTracks(book, preferCache: true)
            await model.reloadBook(book.id)
            await loadTracks(book)
        }
        .refreshable {
            await model.reloadBook(book.id)
            await loadTracks(book)
        }
    }

    private func loadTracks(_ book: Book, preferCache: Bool = false) async {
        if let loaded = try? await model.tracks(for: book, preferCache: preferCache) { tracks = loaded }
        if tracks.count == 1, fileChapters.isEmpty, let track = tracks.first, let part = track.part, let server = model.server {
            let url = model.downloads.localURL(bookKey: model.key(book.id), trackID: track.ratingKey) ?? server.streamURL(partKey: part.key)
            let mime = PlayerEngine.mimeType(container: part.container ?? track.media.first?.container, file: part.file)
            let found = await PlayerEngine.chapters(trackID: track.ratingKey, server: server, url: url, mime: mime)
            if found.count > 1 { fileChapters = found }
        }
    }

    private func chapterList(_ book: Book) -> some View {
        let shown = showAllTracks ? fileChapters : Array(fileChapters.prefix(8))
        return sectionCard("Chapters") {
            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, chapter in
                    Button {
                        Task { await player.start(book, model: model, from: chapter.start) }
                    } label: {
                        HStack {
                            Text("\(index + 1)")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 30, alignment: .leading)
                            Text(chapter.title).lineLimit(1)
                            Spacer()
                            Text(TimeFormat.clock(min(chapter.end, tracks.first?.seconds ?? chapter.end) - chapter.start))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if index < shown.count - 1 { Divider() }
                }
                if fileChapters.count > 8 {
                    Button(showAllTracks ? "Show Less" : "Show All \(fileChapters.count)") {
                        withAnimation(.smooth) { showAllTracks.toggle() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.top, 10)
                }
            }
        }
    }

    private var totalDuration: TimeInterval? {
        let sum = tracks.reduce(0) { $0 + $1.seconds }
        return sum > 0 ? sum : model.book(bookID)?.duration
    }

    // MARK: Sections

    private func header(_ book: Book) -> some View {
        VStack(spacing: 14) {
            CoverView(url: model.imageURL(book.thumb, size: 800), title: book.title, cornerRadius: 14)
                .frame(maxWidth: 260)
                .shadow(color: .black.opacity(0.35), radius: 24, y: 14)
                .padding(.top, 12)
            VStack(spacing: 6) {
                Text(book.title)
                    .font(.system(.title, design: .serif).weight(.bold))
                    .multilineTextAlignment(.center)
                if let subtitle = book.subtitle {
                    Text(subtitle)
                        .font(.system(.title3, design: .serif))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if let authorID = book.authorID {
                    NavigationLink(value: Route.author(authorID)) {
                        Text(book.author).font(.headline).foregroundStyle(.tint)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(book.author).font(.headline)
                }
                if !book.narrators.isEmpty {
                    Text("Narrated by \(book.narrators.joined(separator: ", "))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let series = book.series, let label = book.seriesLabel {
                    NavigationLink(value: Route.series(series)) {
                        Label(label, systemImage: "square.stack.3d.up")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal)
        }
    }

    private func actions(_ book: Book) -> some View {
        let isCurrent = player.book?.id == book.id
        let fraction = model.progressFraction(book)
        return VStack(spacing: 14) {
            HStack(spacing: 12) {
                Button {
                    Task {
                        if isCurrent { player.togglePlayPause() } else { await player.start(book, model: model) }
                    }
                } label: {
                    HStack {
                        if player.isLoading && !isCurrent {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: isCurrent && player.isPlaying ? "pause.fill" : "play.fill")
                        }
                        Text(playTitle(book, isCurrent: isCurrent, fraction: fraction))
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)

                DownloadButton(book: book)
            }
            if fraction > 0, fraction < 0.995 {
                VStack(spacing: 6) {
                    ProgressView(value: fraction).tint(.accentColor)
                    HStack {
                        Text("\(Int(fraction * 100))% complete")
                        Spacer()
                        if let remaining = model.remainingTime(book) { Text("\(TimeFormat.duration(remaining)) left") }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 20)
    }

    private func playTitle(_ book: Book, isCurrent: Bool, fraction: Double) -> String {
        if isCurrent { return player.isPlaying ? "Pause" : "Resume" }
        if fraction > 0 && fraction < 0.995 { return "Resume" }
        if fraction >= 0.995 { return "Listen Again" }
        return "Play"
    }

    private func about(_ summary: String) -> some View {
        sectionCard("About") {
            VStack(alignment: .leading, spacing: 8) {
                Text(summary)
                    .lineLimit(summaryExpanded ? nil : 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(summaryExpanded ? "Less" : "More") {
                    withAnimation(.smooth) { summaryExpanded.toggle() }
                }
                .font(.subheadline.weight(.semibold))
            }
        }
    }

    private func trackList(_ book: Book) -> some View {
        let shown = showAllTracks ? tracks : Array(tracks.prefix(6))
        return sectionCard(tracks.count == 1 ? "File" : "Chapters") {
            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, track in
                    Button {
                        Task { await play(book, trackIndex: index) }
                    } label: {
                        HStack {
                            Text("\(index + 1)")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 30, alignment: .leading)
                            Text(track.title.nonEmpty ?? "Part \(index + 1)")
                                .lineLimit(1)
                            Spacer()
                            if (track.viewCount ?? 0) > 0 {
                                Image(systemName: "checkmark").font(.caption).foregroundStyle(.secondary)
                            }
                            Text(TimeFormat.clock(track.seconds))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if index < shown.count - 1 { Divider() }
                }
                if tracks.count > 6 {
                    Button(showAllTracks ? "Show Less" : "Show All \(tracks.count)") {
                        withAnimation(.smooth) { showAllTracks.toggle() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.top, 10)
                }
            }
        }
    }

    private func play(_ book: Book, trackIndex: Int) async {
        let start = tracks.prefix(trackIndex).reduce(0) { $0 + $1.seconds }
        await player.start(book, model: model, from: start)
    }

    private func details(_ book: Book) -> some View {
        sectionCard("Details") {
            VStack(alignment: .leading, spacing: 14) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                    if let duration = totalDuration { detailRow("Length", TimeFormat.duration(duration)) }
                    if let date = book.releaseDate ?? book.displayYear { detailRow("Released", date) }
                    if let publisher = book.publisher?.nonEmpty { detailRow("Publisher", publisher) }
                    if let language = book.language { detailRow("Language", language) }
                    if let added = book.addedAt { detailRow("Added", added.formatted(date: .abbreviated, time: .omitted)) }
                    if !tracks.isEmpty { detailRow("Files", "\(tracks.count)") }
                }
                .font(.subheadline)
                if !book.genres.isEmpty {
                    Text("Genres").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ChipList(items: book.genres) { Route.genre($0) }
                }
                if !book.collections.isEmpty {
                    Text("Collections").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ChipList(items: book.collections) { Route.collection($0) }
                }
                if !book.tags.isEmpty {
                    Text("Tags").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ChipList(items: book.tags)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value)
        }
    }

    private func sectionCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(.title3, design: .serif).weight(.bold))
            content()
        }
        .padding(18)
        .background(Color(uiColor: .secondarySystemBackground).opacity(0.75), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 16)
    }
}

struct DownloadButton: View {
    let book: Book
    @Environment(AppModel.self) private var model

    var body: some View {
        let key = model.key(book.id)
        Button {
            switch model.downloads.state(for: key) {
            case .downloaded: model.downloads.remove(key)
            case .downloading: model.downloads.cancel(key)
            default: Task { await model.downloads.download(book, model: model) }
            }
        } label: {
            Group {
                switch model.downloads.state(for: key) {
                case .downloaded:
                    Image(systemName: "checkmark.circle.fill")
                case .downloading(let progress):
                    ZStack {
                        Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 3)
                        Circle().trim(from: 0, to: progress).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
                        Image(systemName: "stop.fill").font(.system(size: 9))
                    }
                    .frame(width: 22, height: 22)
                case .failed:
                    Image(systemName: "exclamationmark.arrow.circlepath")
                case .notDownloaded:
                    Image(systemName: "arrow.down")
                }
            }
            .font(.title3)
            .frame(width: 30, height: 30)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .accessibilityLabel("Download")
    }
}
