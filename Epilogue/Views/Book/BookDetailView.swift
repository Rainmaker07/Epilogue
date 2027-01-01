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
    @State private var isWide = false
    @State private var chapterTab = ChapterTab.chapters
    @State private var chaptersSearching = false
    /// The file whose chapters were already looked for, so a file without any isn't read again and again.
    @State private var chaptersChecked: String?

    enum ChapterTab: String, CaseIterable { case chapters = "Chapters", bookmarks = "Bookmarks", history = "History", details = "Details" }

    var body: some View {
        if let book = model.book(bookID) {
            content(book)
        } else {
            ContentUnavailableView("Book not found", systemImage: "book.closed")
        }
    }

    private func content(_ book: Book) -> some View {
        Group {
            if isWide {
                HStack(alignment: .top, spacing: 0) {
                    ScrollView { about(book).padding(.bottom, 32) }.frame(maxWidth: 400)
                    ScrollView { sections(book).padding(.vertical, 20) }
                }
            } else {
                ScrollView {
                    VStack(spacing: 26) {
                        about(book)
                        sections(book)
                    }
                    .padding(.bottom, 32)
                }
            }
        }
        // An iPad held sideways has room for the chapters next to the book.
        .onGeometryChange(for: Bool.self) { $0.size.width >= 780 && $0.size.width > $0.size.height } action: { isWide = $0 }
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
                DownloadButton(book: book)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { showEditor = true } label: { Label("Edit Metadata", systemImage: "pencil") }
                    BookmarkShareButton(book: book)
                    Button {
                        Task { await player.start(book, model: model, from: 0) }
                    } label: { Label("Play from Beginning", systemImage: "backward.end") }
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
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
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
            chaptersChecked = nil
            await model.reloadBook(book.id)
            await loadTracks(book, reread: true)
        }
    }

    private func about(_ book: Book) -> some View {
        VStack(spacing: 22) {
            header(book)
            actions(book)
            ReadAlongButtons(book: book)
            if let summary = book.summary.nonEmpty { about(summary) }
        }
    }

    private func sections(_ book: Book) -> some View {
        VStack(spacing: 22) {
            Picker("Section", selection: $chapterTab) {
                ForEach(ChapterTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            switch chapterTab {
            case .chapters:
                if tracks.count == 1, fileChapters.count > 1 { chapterList(book) }
                else if !tracks.isEmpty { trackList(book) }
            case .bookmarks: bookmarkList(book)
            case .history: historyList(book)
            case .details: details(book)
            }
            if let notes = book.overlay.notes?.nonEmpty {
                sectionCard("Notes") { Text(notes).frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
    }

    private func loadTracks(_ book: Book, preferCache: Bool = false, reread: Bool = false) async {
        if let loaded = try? await model.tracks(for: book, preferCache: preferCache), loaded != tracks { tracks = loaded }
        if tracks.count == 1, fileChapters.isEmpty || reread, let track = tracks.first, chaptersChecked != track.ratingKey, let part = track.part, let server = model.server {
            chaptersSearching = true
            defer { chaptersSearching = false }
            let url = model.downloads.localURL(bookKey: model.key(book.id), trackID: track.ratingKey) ?? server.streamURL(partKey: part.key)
            let mime = PlayerEngine.mimeType(container: part.container ?? track.media.first?.container, file: part.file)
            let found = await PlayerEngine.chapters(trackID: track.ratingKey, server: server, url: url, mime: mime, partKey: part.key, reread: reread)
            guard !Task.isCancelled else { return }
            chaptersChecked = track.ratingKey
            if found.count > 1 { fileChapters = found.clamped(to: track.seconds) }
        }
    }

    /// Index of the chapter the listener is in (live while playing, otherwise from the saved position).
    private func currentChapterIndex(_ book: Book) -> Int? {
        if player.book?.id == book.id { return player.currentChapterIndex }
        let fraction = model.progressFraction(book)
        guard fraction > 0, fraction < 0.995, let total = totalDuration else { return nil }
        return fileChapters.lastIndex { $0.start <= fraction * total }
    }

    private func chapterList(_ book: Book) -> some View {
        let shown = showAllTracks ? fileChapters : Array(fileChapters.prefix(12))
        let current = currentChapterIndex(book)
        return VStack(spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, chapter in
                let length = min(chapter.end, tracks.first?.seconds ?? chapter.end) - chapter.start
                Button {
                    Task { await player.start(book, model: model, from: chapter.start) }
                } label: {
                    HStack(spacing: 28) {
                        // Long names wrap instead of being cut off.
                        Text(chapter.title)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Group {
                            if index == current && player.book?.id == book.id { ChapterCountdown(end: chapter.end) }
                            else { Text(TimeFormat.clock(length)) }
                        }
                            .font(.ui(.callout).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .font(.ui(.body))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 15)
                    .background(index == current ? Color.accentColor.opacity(0.28) : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if index < shown.count - 1 { Divider().padding(.horizontal, 20) }
            }
            if fileChapters.count > 12 {
                Button(showAllTracks ? "Show Less" : "Show All \(fileChapters.count)") {
                    withAnimation(.smooth) { showAllTracks.toggle() }
                }
                .font(.ui(.subheadline, .semibold))
                .padding(.vertical, 14)
            }
        }
        .background(Color(uiColor: .secondarySystemBackground).opacity(0.75), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 16)
    }

    private func bookmarkList(_ book: Book) -> some View {
        let items = model.bookmarks.list(for: model.key(book.id))
        return Group {
            if items.isEmpty {
                sectionCard("Bookmarks") {
                    Text("No bookmarks yet. Tap the bookmark button in the player to add one.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        Button {
                            Task { await player.start(book, model: model, from: item.position) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.chapterTitle ?? "Bookmark").multilineTextAlignment(.leading)
                                    if !item.note.isEmpty {
                                        Text(item.note).font(.ui(.subheadline)).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }
                                Spacer()
                                Text(TimeFormat.clock(item.position))
                                    .font(.ui(.body).monospacedDigit()).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 20).padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if item.id != items.last?.id { Divider().padding(.leading, 20) }
                    }
                }
                .background(Color(uiColor: .secondarySystemBackground).opacity(0.75), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(.horizontal, 16)
            }
        }
    }

    private func historyList(_ book: Book) -> some View {
        let items = model.stats.history(for: model.key(book.id))
        return Group {
            if items.isEmpty {
                sectionCard("History") {
                    Text("Your listening sessions for this book will appear here.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(items.prefix(50)) { item in
                        Button {
                            Task { await player.start(book, model: model, from: item.from) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.end.formatted(date: .abbreviated, time: .shortened))
                                    Text("\(TimeFormat.clock(item.from)) \u{2192} \(TimeFormat.clock(item.to))")
                                        .font(.ui(.subheadline).monospacedDigit()).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(TimeFormat.duration(item.seconds))
                                    .font(.ui(.body)).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 20).padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if item.id != items.prefix(50).last?.id { Divider().padding(.leading, 20) }
                    }
                }
                .background(Color(uiColor: .secondarySystemBackground).opacity(0.75), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(.horizontal, 16)
            }
        }
    }

    /// "24h 38m • 1851 • 135 chapters"
    private func facts(_ book: Book) -> String {
        let count = fileChapters.count > 1 ? fileChapters.count : tracks.count
        return [
            totalDuration.map { TimeFormat.duration($0) },
            book.displayYear,
            count > 1 ? "\(count) chapters" : nil,
        ].compactMap { $0 }.joined(separator: " \u{2022} ")
    }

    private static func longDate(_ iso: String) -> String? {
        // Plex dates are days in UTC; showing them in local time could be a day off.
        var style = Date.FormatStyle.dateTime.day().month(.wide).year()
        style.timeZone = .gmt
        return TimeFormat.plexDay.date(from: iso).map { $0.formatted(style) }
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
                    .font(.display(.title, .bold))
                    .multilineTextAlignment(.center)
                if let subtitle = book.subtitle {
                    Text(subtitle)
                        .font(.display(.title3))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if let authorID = book.authorID {
                    NavigationLink(value: Route.author(authorID)) {
                        Text(book.author).font(.ui(.headline)).foregroundStyle(.tint)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(book.author).font(.ui(.headline))
                }
                if !book.narrators.isEmpty {
                    Text("Narrated by \(book.narrators.joined(separator: ", "))")
                        .font(.ui(.subheadline))
                        .foregroundStyle(.secondary)
                }
                if let line = facts(book).nonEmpty {
                    Text(line).font(.ui(.subheadline)).foregroundStyle(.secondary)
                }
                if let series = book.series, let label = book.seriesLabel {
                    NavigationLink(value: Route.series(series)) {
                        Label(label, systemImage: "square.stack.3d.up")
                            .font(.ui(.subheadline, .medium))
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
                    .font(.ui(.headline))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
            }
            if fraction > 0, fraction < 0.995 {
                VStack(spacing: 6) {
                    ProgressView(value: fraction).tint(.accentColor)
                    HStack {
                        Text("\(Int(fraction * 100))% complete")
                        Spacer()
                        if let remaining = model.remainingTime(book) { Text("\(TimeFormat.duration(remaining)) left") }
                    }
                    .font(.ui(.caption))
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 20)
    }

    private func playTitle(_ book: Book, isCurrent: Bool, fraction: Double) -> String {
        if isCurrent { return player.isPlaying ? "Pause" : "Resume" }
        if fraction > 0 && fraction < 0.995 {
            if let remaining = model.remainingTime(book) { return "Resume \u{2022} \(TimeFormat.duration(remaining))" }
            return "Resume"
        }
        if fraction >= 0.995 { return "Listen Again" }
        return "Play"
    }

    private func about(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(summary)
                .font(.ui(.body))
                .lineLimit(summaryExpanded ? nil : 3)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(summaryExpanded ? "less" : "more") {
                withAnimation(.smooth) { summaryExpanded.toggle() }
            }
            .font(.ui(.subheadline, .semibold))
        }
        .padding(.horizontal, 20)
    }

    private func trackList(_ book: Book) -> some View {
        let current = tracks.count > 1 ? currentFileIndex(book) : nil
        // Six files, starting a little before the one you're in.
        let first = showAllTracks ? 0 : max(0, min((current ?? 0) - 1, tracks.count - 6))
        let shown = showAllTracks ? tracks : Array(tracks.dropFirst(first).prefix(6))
        return sectionCard(tracks.count == 1 ? "File" : "Chapters") {
            VStack(spacing: 0) {
                if tracks.count == 1 {
                    Text(chaptersSearching ? "Looking for chapters in the file…" : "No chapters found in this file.")
                        .font(.ui(.footnote)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 8)
                }
                ForEach(Array(shown.enumerated()), id: \.element.id) { position, track in
                    let index = first + position
                    Button {
                        Task { await play(book, trackIndex: index) }
                    } label: {
                        HStack {
                            Text("\(index + 1)")
                                .font(.ui(.subheadline).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 30, alignment: .leading)
                            Text(track.title.nonEmpty ?? "Part \(index + 1)")
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 20)
                            if index == current {
                                Image(systemName: "play.fill").font(.ui(.caption)).foregroundStyle(.tint)
                                    .accessibilityLabel("You are here")
                            } else if (track.viewCount ?? 0) > 0 {
                                Image(systemName: "checkmark").font(.ui(.caption)).foregroundStyle(.secondary)
                            }
                            Text(TimeFormat.clock(track.seconds))
                                .font(.ui(.subheadline).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if position < shown.count - 1 { Divider() }
                }
                if tracks.count > 6 {
                    Button(showAllTracks ? "Show Less" : "Show All \(tracks.count)") {
                        withAnimation(.smooth) { showAllTracks.toggle() }
                    }
                    .font(.ui(.subheadline, .semibold))
                    .padding(.top, 10)
                }
            }
        }
    }

    /// The file the listener is in (live while playing, otherwise from the saved position).
    private func currentFileIndex(_ book: Book) -> Int? {
        if player.book?.id == book.id { return player.currentTrackIndex }
        let fraction = model.progressFraction(book)
        guard fraction > 0, fraction < 0.995 else { return nil }
        let position = fraction * tracks.reduce(0) { $0 + $1.seconds }
        var start = 0.0
        for (index, track) in tracks.enumerated() {
            start += track.seconds
            if position < start { return index }
        }
        return nil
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
                    if let date = book.releaseDate ?? book.displayYear { detailRow("Released", Self.longDate(date) ?? date) }
                    if let publisher = book.publisher?.nonEmpty { detailRow("Publisher", publisher) }
                    if let language = book.language { detailRow("Language", language) }
                    if let added = book.addedAt { detailRow("Added", added.formatted(date: .abbreviated, time: .omitted)) }
                    if !tracks.isEmpty { detailRow("Files", "\(tracks.count)") }
                }
                .font(.ui(.subheadline))
                if !book.genres.isEmpty {
                    Text("Genres").font(.ui(.caption, .semibold)).foregroundStyle(.secondary)
                    ChipList(items: book.genres) { Route.genre($0) }
                }
                if !book.collections.isEmpty {
                    Text("Collections").font(.ui(.caption, .semibold)).foregroundStyle(.secondary)
                    ChipList(items: book.collections) { Route.collection($0) }
                }
                if !book.tags.isEmpty {
                    Text("Tags").font(.ui(.caption, .semibold)).foregroundStyle(.secondary)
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
            Text(title).font(.display(.title3, .bold))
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
    @State private var confirmRemoval = false

    var body: some View {
        let key = model.key(book.id)
        Button {
            switch model.downloads.state(for: key) {
            case .downloaded: confirmRemoval = true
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
        }
        // No glass of its own: the navigation bar already draws the pill behind it.
        .accessibilityLabel(model.downloads.state(for: key).actionName)
        .confirmationDialog("Remove this download?", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("Remove Download", role: .destructive) { model.downloads.remove(key) }
        } message: {
            Text("The book stays in your library and can be downloaded again.")
        }
    }
}

/// Time left in the chapter that's playing. Its own view, so only this text updates every half second.
private struct ChapterCountdown: View {
    let end: TimeInterval
    @Environment(PlayerEngine.self) private var player

    var body: some View {
        Text("-" + TimeFormat.clock(max(0, end - player.position)))
    }
}
