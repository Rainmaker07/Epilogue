import SwiftUI

/// The audiobook Home screen. Which sections show, and their order, is set in the customize sheet.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var showCustomize = false
    @State private var showStats = false
    @State private var query = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                OfflineBanner()
                ForEach(model.home.sections.filter(\.enabled)) { entry in
                    sectionView(entry.id)
                }
            }
            .padding(.vertical, 12)
        }
        .navigationTitle("Home")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                ModePill(mode: .audiobooks)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showCustomize = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("Customize Home")
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search books and authors")
        .overlay { if !query.trimmingCharacters(in: .whitespaces).isEmpty { HomeSearchResults(query: query) } }
        .sheet(isPresented: $showCustomize) { HomeCustomizeView() }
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
            if model.books.isEmpty, query.isEmpty {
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

    @ViewBuilder private func sectionView(_ section: HomeSection) -> some View {
        switch section {
        case .stats:
            StatsTiles { showStats = true }
        default:
            let books = model.books(for: section)
            if !books.isEmpty {
                HomeShelf(section: section, books: books)
            }
        }
    }
}

// MARK: - Mode switcher

/// The "● Audiobooks" pill. A tap switches between audiobooks and music, holding it shows the connection.
struct ModePill: View {
    let mode: AppMode
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var showModes = false
    @State private var connection: ConnectionSheet?

    /// Green only while the Plex server answers; grey while checking; red when it can't be reached.
    private var statusColor: Color {
        guard model.isOnline else { return .red }
        switch model.serverConnection {
        case .connected: return .green
        case .checking: return .gray
        case .unreachable: return .red
        }
    }

    private var statusText: String {
        guard model.isOnline else { return "Offline" }
        switch model.serverConnection {
        case .connected: return "Connected to server"
        case .checking: return "Checking connection"
        case .unreachable: return "Server unreachable"
        }
    }

    var body: some View {
        // The menu is the long press; a plain tap is its "primary action".
        Menu {
            Section("\(model.server?.name ?? "No server") · \(statusText)") {
                Button { connection = .check } label: { Label("Check Connection", systemImage: "waveform.path.ecg") }
                Button { connection = .change } label: { Label("Change or Add Connection", systemImage: "server.rack") }
            }
        } label: {
            HStack(spacing: 8) {
                Circle().fill(statusColor).frame(width: 9, height: 9)
                Text(mode == .audiobooks ? "Audiobooks" : "Music").font(.ui(.subheadline, .semibold))
            }
            .padding(.horizontal, 4)
        } primaryAction: {
            showModes = true
        }
        .popover(isPresented: $showModes) { modes.presentationCompactAdaptation(.popover) }
        .sheet(item: $connection) { ConnectionSheetView(purpose: $0) }
        .accessibilityLabel("Switch mode")
        .accessibilityValue(statusText)
        .accessibilityHint("Hold for connection options")
        .task(id: scenePhase) {
            // Not while the screen is off or another app is in front.
            while !Task.isCancelled, scenePhase == .active {
                await model.checkConnection()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .onChange(of: model.isOnline) { Task { await model.checkConnection() } }
    }

    private var modes: some View {
        VStack(spacing: 0) {
            modeRow(.audiobooks, "Audiobooks", "books.vertical")
            Divider()
            modeRow(.music, "Music", "music.note")
        }
        .frame(width: 220)
    }

    private func modeRow(_ value: AppMode, _ title: String, _ symbol: String) -> some View {
        Button {
            showModes = false
            model.setMode(value)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).frame(width: 24)
                Text(title).font(.ui(.body))
                Spacer()
                if mode == value { Image(systemName: "checkmark").font(.ui(.footnote, .semibold)) }
            }
            .padding(.horizontal, 16)
            .frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(mode == value ? .isSelected : [])
    }
}

// MARK: - Shelves

struct HomeShelf: View {
    let section: HomeSection
    let books: [Book]
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: Route.homeList(section)) {
                HStack {
                    Text(section.title)
                        .font(.display(.title2, .bold))
                    Spacer()
                    Image(systemName: "chevron.right").font(.ui(.subheadline, .semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(books.prefix(15)) { book in
                        NavigationLink(value: Route.book(book.id)) {
                            VStack(alignment: .leading, spacing: 6) {
                                CoverView(url: model.imageURL(book.thumb, size: 400), title: book.title, cornerRadius: 10)
                                    .frame(width: 150, height: 150)
                                    .overlay(alignment: .topTrailing) { badge(book) }
                                    .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
                                Text(caption(book))
                                    .font(.ui(.subheadline))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .frame(width: 150, alignment: .leading)
                            }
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

    @ViewBuilder private func badge(_ book: Book) -> some View {
        switch section {
        case .continueListening:
            ProgressRing(fraction: model.progressFraction(book)).padding(8)
        case .finished:
            Image(systemName: "checkmark.circle.fill")
                .font(.ui(.title3)).foregroundStyle(.white, .green).padding(6)
        default:
            if model.downloads.isDownloaded(model.key(book.id)) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.ui(.title3)).foregroundStyle(.white, .green).padding(6)
            }
        }
    }

    private func caption(_ book: Book) -> String {
        switch section {
        case .continueListening:
            if let remaining = model.remainingTime(book) { return "\(TimeFormat.duration(remaining)) remaining" }
            let fraction = model.progressFraction(book)
            if fraction > 0, let total = book.duration { return "\(TimeFormat.duration(total * (1 - fraction))) remaining" }
            return book.duration.map { TimeFormat.duration($0) } ?? "Started"
        case .recentlyAdded:
            guard let added = book.addedAt else { return book.author }
            return added.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
        case .finished:
            return model.lastPlayed(book).map { $0.formatted(date: .abbreviated, time: .omitted) } ?? book.author
        default:
            return book.author
        }
    }
}

/// A tan glass bead; a bright arc along its rim shows how far into the book you are.
struct ProgressRing: View {
    let fraction: Double
    private let tan = Color(red: 0.76, green: 0.58, blue: 0.43)

    var body: some View {
        ZStack {
            Circle().fill(tan.opacity(0.55))
            Circle().stroke(.white.opacity(0.12), lineWidth: 3).padding(5)
            Circle().trim(from: 0, to: max(0.05, min(fraction, 1)))
                .stroke(.white.opacity(0.95), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(5)
                .shadow(color: .white.opacity(0.5), radius: 2)
        }
        .frame(width: 36, height: 36)
        .glassEffect(.regular.tint(tan.opacity(0.7)), in: Circle())
    }
}

// MARK: - Stats tiles

struct StatsTiles: View {
    var onOpen: () -> Void
    @Environment(AppModel.self) private var model
    @AppStorage("home.timeRange") private var range = 1

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(model.home.tiles.filter(\.enabled)) { entry in
                    tile(entry.id)
                        .onTapGesture(perform: onOpen)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .contentMargins(.horizontal, 20, for: .scrollContent)
    }

    @ViewBuilder private func tile(_ kind: StatTile) -> some View {
        switch kind {
        case .listeningTime:
            let days = model.stats.daily(range)
            let total = days.reduce(0) { $0 + $1.seconds }
            card(title: "Listening Time", accessory: {
                Menu {
                    Picker("Range", selection: $range) {
                        Text("Today").tag(1)
                        Text("7 Days").tag(7)
                        Text("30 Days").tag(30)
                    }
                } label: {
                    Text(range == 1 ? "Today" : "\(range) Days")
                        .font(.ui(.subheadline)).padding(.horizontal, 14).padding(.vertical, 6)
                        .glassEffect(.regular, in: Capsule())
                }
            }) {
                HStack(spacing: 14) {
                    Image(systemName: "clock.fill").font(.ui(.title)).frame(width: 44)
                    VStack(alignment: .leading) {
                        Text(TimeFormat.duration(total)).font(.display(.largeTitle, .bold))
                        if range > 1 {
                            Text("\(TimeFormat.duration(total / Double(range))) a day")
                                .font(.ui(.subheadline)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        case .listeningStreak:
            let streak = model.stats.streak
            card(title: "Listening Streak", accessory: { EmptyView() }) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 14) {
                        Image(systemName: "calendar").font(.ui(.title)).frame(width: 44)
                        Text(streak == 1 ? "1 day" : "\(streak) days").font(.display(.largeTitle, .bold))
                    }
                    weekDots
                }
            }
        case .booksFinished:
            let finished = model.books.filter { model.isFinished($0) }.count
            card(title: "Books Finished", accessory: { EmptyView() }) {
                HStack(spacing: 14) {
                    Image(systemName: "checkmark.circle.fill").font(.ui(.title)).frame(width: 44)
                    Text("\(finished)").font(.display(.largeTitle, .bold))
                }
            }
        }
    }

    private var weekDots: some View {
        let calendar = Calendar.current
        let totals = model.stats.dayTotals
        return HStack(spacing: 8) {
            ForEach((0..<7).reversed(), id: \.self) { offset in
                let date = calendar.date(byAdding: .day, value: -offset, to: Date()) ?? Date()
                let active = (totals[StatsStore.dayKey(date)] ?? 0) >= 60
                let letter = String(calendar.veryShortWeekdaySymbols[calendar.component(.weekday, from: date) - 1])
                Text(letter)
                    .font(.ui(.caption2, .bold))
                    .frame(width: 22, height: 22)
                    .foregroundStyle(active ? .white : .secondary)
                    .background(Circle().fill(active ? Color.green : Color.clear))
                    .overlay(Circle().stroke(Color.secondary.opacity(0.5), lineWidth: active ? 0 : 1.5))
            }
        }
    }

    private func card<Accessory: View, Content: View>(
        title: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(title).font(.display(.title3, .semibold)).foregroundStyle(.secondary)
                accessory()
            }
            content()
        }
        .padding(18)
        .frame(minWidth: 250, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

// MARK: - Search

struct HomeSearchResults: View {
    let query: String
    @Environment(AppModel.self) private var model

    var body: some View {
        let text = query.trimmingCharacters(in: .whitespaces)
        let books = model.books.filter { $0.matches(text) }
        let authors = model.authors.filter { $0.name.localizedStandardContains(text) }
        List {
            if !authors.isEmpty {
                Section("Authors") {
                    ForEach(authors.prefix(10)) { author in
                        NavigationLink(value: Route.author(author.id)) {
                            HStack(spacing: 12) {
                                AuthorAvatar(url: model.imageURL(author.thumb, size: 120), name: author.name, size: 40)
                                Text(author.name)
                            }
                        }
                    }
                }
            }
            if !books.isEmpty {
                Section("Books") {
                    ForEach(books.prefix(60)) { book in
                        NavigationLink(value: Route.book(book.id)) { BookRow(book: book) }
                    }
                }
            }
        }
        .background(Color(.systemBackground))
        .overlay {
            if books.isEmpty && authors.isEmpty { ContentUnavailableView.search(text: text) }
        }
    }
}
