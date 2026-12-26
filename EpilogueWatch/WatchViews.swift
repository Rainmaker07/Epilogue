import SwiftUI
import UIKit
import WatchKit

enum WatchTheme {
    static let tan = Color(red: 0.85, green: 0.66, blue: 0.47)
    static let ink = Color(red: 0.17, green: 0.11, blue: 0.06)
    static let background = LinearGradient(
        colors: [Color(red: 0.34, green: 0.21, blue: 0.16), Color(red: 0.10, green: 0.07, blue: 0.06)],
        startPoint: .topLeading, endPoint: .bottom
    )
}

extension View {
    /// Glass on watchOS 26, a plain fill on older watches.
    @ViewBuilder func watchSurface<S: Shape>(_ shape: S, highlighted: Bool = false) -> some View {
        if highlighted {
            background(WatchTheme.tan, in: shape).foregroundStyle(WatchTheme.ink)
        } else if #available(watchOS 26, *) {
            glassEffect(.regular.interactive(), in: shape)
        } else {
            background(.white.opacity(0.15), in: shape)
        }
    }
}

struct WatchRootView: View {
    private enum Page { case home, player }

    @Environment(WatchModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var page = Page.home
    /// Opens on the player when something is playing, but only once per visit.
    @State private var choosePage = true

    var body: some View {
        @Bindable var model = model
        TabView(selection: $page) {
            WatchHomeView { page = .player }.tag(Page.home)
            WatchPlayerView(isShowing: page == .player).tag(Page.player)
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .onChange(of: model.state.now?.isPlaying, initial: true) { _, playing in
            if choosePage, playing == true {
                choosePage = false
                page = .player
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.refresh() }
            if phase == .background { choosePage = true }
        }
        .alert("Epilogue", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.problem ?? "")
        }
    }
}

struct WatchCover: View {
    let path: String?
    let size: CGFloat
    @Environment(WatchModel.self) private var model

    var body: some View {
        Group {
            if let path, let image = model.covers[path] {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    WatchTheme.tan.opacity(0.3)
                    Image(systemName: "book.closed.fill").foregroundStyle(WatchTheme.tan)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
        // Asked again once the phone answers, in case it wasn't reachable the first time.
        .task(id: "\(path ?? "")\(model.isConnected)") { model.loadCover(path) }
    }
}

// MARK: - Home

struct WatchHomeView: View {
    let openPlayer: () -> Void
    @Environment(WatchModel.self) private var model

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 6) {
                    // Without the phone these are the ones that play.
                    if !model.isConnected, !WatchLibrary.shared.books.isEmpty { offlineLink }
                    if !model.state.isSignedIn {
                        note("Sign in to Plex in Epilogue on your iPhone first.")
                    } else if model.state.recents.isEmpty {
                        note(model.isConnected ? "No books yet." : "Open Epilogue on your iPhone once to load your books.")
                    }
                    ForEach(Array(model.state.recents.enumerated()), id: \.element.id) { index, book in
                        row(book, first: index == 0)
                    }
                    if !model.isConnected, !model.state.recents.isEmpty {
                        note("Looking for your iPhone\u{2026}")
                    }
                    if model.isConnected || WatchLibrary.shared.books.isEmpty { offlineLink }
                }
                .padding(.horizontal, 4)
            }
            .navigationTitle("Epilogue")
            .containerBackground(WatchTheme.background, for: .navigation)
        }
    }

    private var offlineLink: some View {
        NavigationLink { WatchOfflineView() } label: {
            Label("On This Watch", systemImage: "applewatch")
                .font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.vertical, 6)
    }

    private func row(_ book: WatchBook, first: Bool) -> some View {
        let isLoaded = model.state.now.map { !$0.isMusic && $0.id == book.id } ?? false
        return Button {
            // The loaded book just opens (and carries on if it was paused).
            if isLoaded {
                if model.state.now?.isPlaying == false { model.togglePlayPause() }
            } else {
                model.start(book)
            }
            openPlayer()
        } label: {
            HStack(spacing: 8) {
                WatchCover(path: book.cover, size: first ? 42 : 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title).font(.system(size: 14, weight: .semibold)).lineLimit(2).minimumScaleFactor(0.85)
                    Text(book.remaining ?? book.author).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    if first { ProgressView(value: min(1, max(0, book.fraction))).tint(WatchTheme.tan) }
                }
                Spacer(minLength: 0)
            }
            .padding(7)
            .frame(maxWidth: .infinity)
            .background(first ? WatchTheme.tan.opacity(0.28) : .white.opacity(0.11),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Player

struct WatchPlayerView: View {
    private enum Screen: Hashable { case chapters, sleep, speed }

    let isShowing: Bool

    @Environment(WatchModel.self) private var model
    @State private var path: [Screen] = []
    @State private var bookmarked: String?

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if model.startingID != nil {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Starting on iPhone\u{2026}").font(.footnote).foregroundStyle(.secondary)
                    }
                } else if let now = model.state.now {
                    player(now)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "headphones").font(.title2).foregroundStyle(WatchTheme.tan)
                        Text("Nothing is playing. Swipe right to pick a book.")
                            .font(.footnote).multilineTextAlignment(.center).foregroundStyle(.secondary)
                    }
                }
            }
            .containerBackground(WatchTheme.background, for: .navigation)
            .toolbar {
                if let now = model.state.now, now.chapters.count > 1, model.startingID == nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { path = [.chapters] } label: { Image(systemName: "list.bullet") }
                            .accessibilityLabel("Chapters")
                    }
                }
            }
            .navigationDestination(for: Screen.self) { screen in
                switch screen {
                case .chapters: WatchChaptersView { path = [] }
                case .sleep: WatchSleepView()
                case .speed: WatchSpeedView { path = [] }
                }
            }
        }
        .overlay {
            if let bookmarked { confirmation(bookmarked) }
        }
        .animation(.easeInOut(duration: 0.2), value: bookmarked)
    }

    private func player(_ now: WatchNow) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 0) {
                    MarqueeText(now.title).font(.system(size: 16, weight: .semibold))
                    Text(now.subtitle).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                }
                // Follows the crown while this page is showing.
                PhoneVolume(hasCrown: isShowing && path.isEmpty).frame(width: 20, height: 28)
            }
            WatchProgress(now: now).padding(.top, 4)
            Spacer(minLength: 2)
            transport(now)
            Spacer(minLength: 2)
            bottomRow(now)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
        .ignoresSafeArea(edges: .bottom)
        // The layout is made to fit exactly; larger text settings still apply to the lists.
        .dynamicTypeSize(.large)
    }

    private func transport(_ now: WatchNow) -> some View {
        HStack {
            if now.isMusic {
                icon("backward.end.fill", label: "Previous") { model.send(.previous) }
            } else {
                icon(skipSymbol("gobackward", now.skipBack), label: "Skip back") { model.send(.skipBack) }
            }
            Spacer(minLength: 0)
            Button { model.togglePlayPause() } label: {
                Image(systemName: now.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 22))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 48, height: 48)
                    .watchSurface(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(now.isPlaying ? "Pause" : "Play")
            Spacer(minLength: 0)
            if now.isMusic {
                icon("forward.end.fill", label: "Next") { model.send(.next) }
            } else {
                icon(skipSymbol("goforward", now.skipForward), label: "Skip forward") { model.send(.skipForward) }
            }
        }
        .padding(.horizontal, 4)
    }

    /// Only these numbers exist as symbols.
    private func skipSymbol(_ base: String, _ seconds: Int) -> String {
        [5, 10, 15, 30, 45, 60, 75, 90].contains(seconds) ? "\(base).\(seconds)" : base
    }

    private func icon(_ name: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 24)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func bottomRow(_ now: WatchNow) -> some View {
        HStack(spacing: 6) {
            if now.isMusic {
                pill(highlighted: now.isFavourite, label: "Favourite") {
                    model.setFavourite(!now.isFavourite)
                } content: { Image(systemName: now.isFavourite ? "heart.fill" : "heart") }
                pill(highlighted: now.isShuffled, label: "Shuffle") {
                    model.send(.shuffle)
                } content: { Image(systemName: "shuffle") }
            } else {
                pill(highlighted: now.sleepDeadline != nil || now.sleepsAtChapterEnd, label: "Sleep timer") {
                    path = [.sleep]
                } content: { Image(systemName: "moon.fill") }
                pill(label: "Add bookmark") {
                    let place = now.title
                    model.bookmark {
                        WKInterfaceDevice.current().play(.success)
                        bookmarked = place
                        Task {
                            try? await Task.sleep(for: .seconds(1.6))
                            bookmarked = nil
                        }
                    }
                } content: { Image(systemName: "bookmark.fill") }
                pill(label: "Speed") {
                    path = [.speed]
                } content: { Text(TimeFormat.speed(Float(now.rate))).minimumScaleFactor(0.7).lineLimit(1) }
            }
        }
    }

    private func pill<Content: View>(highlighted: Bool = false, label: String, action: @escaping () -> Void,
                                     @ViewBuilder content: () -> Content) -> some View {
        Button(action: action) {
            content()
                .font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .watchSurface(Capsule(), highlighted: highlighted)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func confirmation(_ place: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "bookmark.fill")
                .font(.system(size: 28))
                .foregroundStyle(WatchTheme.ink)
                .frame(width: 64, height: 64)
                .background(WatchTheme.tan, in: Circle())
            Text("Bookmark added").font(.headline)
            Text(place).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(2)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WatchTheme.background)
        .ignoresSafeArea()
        .transition(.opacity)
    }
}

/// Chapter (or song) progress. Its own view, so only this part updates every second.
struct WatchProgress: View {
    let now: WatchNow

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let length = max(1, now.end - now.start)
            let passed = min(length, max(0, now.position(at: context.date) - now.start))
            VStack(spacing: 2) {
                ProgressView(value: passed, total: length).tint(WatchTheme.tan)
                HStack {
                    Text(TimeFormat.clock(passed))
                    Spacer()
                    Text("-" + TimeFormat.clock(length - passed))
                }
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }
}

/// The system's own control for the iPhone's volume; it listens to the crown while focused.
struct PhoneVolume: WKInterfaceObjectRepresentable {
    /// Only on the player itself; elsewhere the crown scrolls.
    let hasCrown: Bool

    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl {
        let control = WKInterfaceVolumeControl(origin: .companion)
        control.setTintColor(UIColor(red: 0.85, green: 0.66, blue: 0.47, alpha: 1))
        return control
    }

    func updateWKInterfaceObject(_ control: WKInterfaceVolumeControl, context: Context) {
        guard hasCrown else { control.resignFocus(); return }
        // It can only take the crown once it is on screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { control.focus() }
    }
}

// MARK: - Chapters, sleep timer, speed

struct WatchChaptersView: View {
    let done: () -> Void
    @Environment(WatchModel.self) private var model

    var body: some View {
        let now = model.state.now
        ScrollViewReader { proxy in
            List {
                ForEach(Array((now?.chapters ?? []).enumerated()), id: \.offset) { index, chapter in
                    let isCurrent = index == now?.chapterIndex
                    Button {
                        model.send(.chapter(index))
                        done()
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(chapter.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                            Text(TimeFormat.clock(chapter.end - chapter.start))
                                .font(.system(size: 12).monospacedDigit()).opacity(0.75)
                        }
                        .foregroundStyle(isCurrent ? WatchTheme.ink : .white)
                    }
                    .listRowBackground(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(isCurrent ? WatchTheme.tan : .white.opacity(0.11))
                    )
                    .id(index)
                }
            }
            .onAppear { if let index = now?.chapterIndex { proxy.scrollTo(index, anchor: .center) } }
        }
        .navigationTitle("Chapters")
        .containerBackground(WatchTheme.background, for: .navigation)
    }
}

struct WatchSleepView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        ScrollView {
            if let now = model.state.now, now.sleepDeadline != nil || now.sleepsAtChapterEnd {
                running(now)
            } else {
                choices
            }
        }
        .navigationTitle("Sleep")
        .containerBackground(WatchTheme.background, for: .navigation)
    }

    private var choices: some View {
        VStack(spacing: 6) {
            LazyVGrid(columns: [GridItem(spacing: 6), GridItem()], spacing: 6) {
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    Button { model.send(.sleep(minutes: minutes)) } label: {
                        VStack(spacing: 0) {
                            Text("\(minutes)").font(.system(size: 23, weight: .bold))
                            Text("min").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            wide("End of chapter") { model.send(.sleepAtChapterEnd) }
        }
        .padding(.horizontal, 4)
    }

    private func running(_ now: WatchNow) -> some View {
        VStack(spacing: 6) {
            VStack(spacing: 0) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    // End of chapter: the time left in the chapter, at the listening speed.
                    let left = now.sleepDeadline?.timeIntervalSince(context.date)
                        ?? (now.end - now.position(at: context.date)) / max(0.1, now.rate)
                    Text(TimeFormat.clock(max(0, left)))
                        .font(.system(size: 38, weight: .bold).monospacedDigit())
                        .foregroundStyle(WatchTheme.tan)
                }
                Text(now.sleepsAtChapterEnd ? "until the chapter ends" : "until pause")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Button { model.send(.sleepExtend) } label: {
                Text(now.sleepsAtChapterEnd ? "+ 1 chapter" : "+ 15 min")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(WatchTheme.ink)
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .background(WatchTheme.tan, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
            .buttonStyle(.plain)
            wide("Turn off") { model.send(.sleepOff) }
        }
        .padding(.horizontal, 4)
    }

    private func wide(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(.white.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct WatchSpeedView: View {
    let done: () -> Void
    @Environment(WatchModel.self) private var model
    private let speeds: [Double] = [0.75, 0.9, 1, 1.1, 1.2, 1.25, 1.3, 1.4, 1.5, 1.75, 2, 2.5, 3]

    var body: some View {
        let rate = model.state.now?.rate ?? 1
        ScrollViewReader { proxy in
            List {
                ForEach(speeds, id: \.self) { speed in
                    Button {
                        model.send(.speed(speed))
                        done()
                    } label: {
                        HStack {
                            Text(TimeFormat.speed(Float(speed)))
                            Spacer()
                            if abs(rate - speed) < 0.01 { Image(systemName: "checkmark").foregroundStyle(WatchTheme.tan) }
                        }
                    }
                    .id(speed)
                }
            }
            .onAppear { if let near = speeds.first(where: { abs($0 - rate) < 0.01 }) { proxy.scrollTo(near, anchor: .center) } }
        }
        .navigationTitle("Speed")
        .containerBackground(WatchTheme.background, for: .navigation)
    }
}
