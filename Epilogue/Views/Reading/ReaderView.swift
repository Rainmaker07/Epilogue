import SwiftUI
import UniformTypeIdentifiers

/// The colours of the ebook page. The transcript always sits on the cover's colour.
enum ReaderTheme: String, CaseIterable, Identifiable {
    case paper, white, night, cover

    var id: String { rawValue }
    var name: String { rawValue.capitalized }
    var isLight: Bool { self == .paper || self == .white }

    func background(cover: Color) -> Color {
        switch self {
        case .paper: return Color(red: 0.953, green: 0.925, blue: 0.867)
        case .white: return .white
        case .night: return Color(red: 0.08, green: 0.07, blue: 0.09)
        case .cover: return cover
        }
    }

    var text: Color {
        switch self {
        case .paper: return Color(red: 0.165, green: 0.14, blue: 0.11)
        case .white: return .black
        case .night: return Color(red: 0.85, green: 0.82, blue: 0.78)
        case .cover: return .white
        }
    }

    /// Behind the sentence being spoken.
    func highlight(cover: Color, accent: Color) -> Color {
        switch self {
        case .paper, .white: return accent
        case .night: return cover
        case .cover: return .white.opacity(0.24)
        }
    }
}

enum ReaderTab: String {
    case book, transcript
    static let key = "read.tab"
}

/// The Read side of the player: the ebook or the transcript, following the audio, with the controls below.
struct ReaderView: View {
    let book: Book
    @Environment(PlayerEngine.self) private var player
    @Environment(AppModel.self) private var model
    @Environment(\.coverBase) private var cover
    @AppStorage(ReaderTab.key) private var tab = ReaderTab.book
    @AppStorage("read.keepAwake") private var keepAwake = true
    @AppStorage("read.theme") private var theme = ReaderTheme.paper
    @State private var picksFile = false
    private var readAlong: ReadAlong { .shared }

    private var key: String { model.key(book.id) }
    private var showsBook: Bool { readAlong.ebook != nil && tab == .book }

    var body: some View {
        GeometryReader { proxy in
            // A wide iPad has the player beside the text.
            if proxy.size.width >= 780 && proxy.size.width > proxy.size.height {
                HStack(spacing: 0) {
                    sidePane.frame(width: 320)
                    text
                }
            } else {
                VStack(spacing: 0) {
                    text
                    ReaderControls()
                }
            }
        }
        .task(id: book.id) {
            await readAlong.open(key, suggestion: book.language)
            while !Task.isCancelled {
                if player.book?.id == book.id { readAlong.listen(at: player.position, sources: sources, duration: player.duration) }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = keepAwake }
        .onChange(of: keepAwake) { UIApplication.shared.isIdleTimerDisabled = keepAwake }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            readAlong.stop()
        }
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.epub]) { result in
            guard case .success(let url) = result else { return }
            tab = .book
            Task { await readAlong.importEbook(from: url) }
        }
    }

    /// The downloaded files of this book: transcribing needs the audio on the device.
    private var sources: [ReadAlong.Source] {
        player.tracks.compactMap { track in
            model.downloads.localURL(bookKey: key, trackID: track.id).map {
                ReadAlong.Source(url: $0, start: track.start, duration: track.duration)
            }
        }
    }

    private var text: some View {
        VStack(spacing: 0) {
            header
            ReaderStatus(book: book)
            if showsBook, let ebook = readAlong.ebook {
                EbookPage(ebook: ebook, duration: player.duration)
            } else {
                TranscriptPage()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(showsBook ? theme.text : Color.white)
        // The iPad's side pane beside it stays in the cover's colour.
        .background { if showsBook { theme.background(cover: cover).ignoresSafeArea() } }
    }

    @ViewBuilder private var header: some View {
        VStack(spacing: 6) {
            if readAlong.ebook != nil {
                Picker("Show", selection: $tab) {
                    Text("Book").tag(ReaderTab.book)
                    Text("Transcript").tag(ReaderTab.transcript)
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
            } else if readAlong.isOpening {
                ProgressView("Opening the ebook\u{2026}").font(.ui(.footnote))
            } else {
                Button { picksFile = true } label: {
                    Label("Add the ebook", systemImage: "book").font(.ui(.subheadline, .semibold))
                }
                .buttonStyle(.glass)
                .accessibilityHint("Choose an EPUB file without copy protection")
            }
            if let problem = readAlong.importError {
                Text(problem).font(.ui(.footnote)).multilineTextAlignment(.center).padding(.horizontal, 24)
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private var sidePane: some View {
        VStack(spacing: 14) {
            CoverView(url: model.imageURL(book.thumb, size: 512), title: book.title, cornerRadius: 14)
                .frame(width: 230, height: 230)
            PlayerTitles(book: book)
            PlayerScrubber()
            PlayerTransport(isSmall: true)
            Spacer(minLength: 0)
        }
        .padding(20)
        .foregroundStyle(.white)
        .background(cover)
        .environment(\.colorScheme, .dark)
    }
}

/// What is keeping the text from being there yet, if anything.
struct ReaderStatus: View {
    let book: Book
    @Environment(PlayerEngine.self) private var player
    @Environment(AppModel.self) private var model

    var body: some View {
        let readAlong = ReadAlong.shared
        let key = model.key(book.id)
        Group {
            if !model.downloads.isDownloaded(key) {
                download(key)
            } else if case .failed(let problem) = readAlong.status {
                VStack(spacing: 8) {
                    Text(problem).multilineTextAlignment(.center)
                    Button("Try Again") { readAlong.retry() }.buttonStyle(.glass)
                }
            } else if readAlong.status == .loadingLanguage {
                busy("Downloading the language\u{2026}")
            } else if readAlong.status == .listening && !readAlong.hasHeard(player.position) {
                busy("Listening to this part\u{2026}")
            }
        }
        .font(.ui(.footnote))
        .padding(.horizontal, 24)
    }

    private func busy(_ words: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(words)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func download(_ key: String) -> some View {
        if case .downloading(let progress) = model.downloads.state(for: key) {
            busy("Downloading the book \u{2022} \(Int(progress * 100))%")
        } else {
            VStack(spacing: 8) {
                Text("Download the book to make its transcript and follow along.")
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button { Task { await model.downloads.download(book, model: model) } } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.glass)
            }
            .padding(.vertical, 6)
        }
    }
}

/// Position, speed, skipping and the sleep timer, under the text.
struct ReaderControls: View {
    @Environment(PlayerEngine.self) private var player
    @Environment(\.coverBase) private var cover
    @AppStorage("player.skipBack") private var skipBack: Double = 15
    @AppStorage("player.skipForward") private var skipForward: Double = 30
    @State private var showSpeed = false

    var body: some View {
        VStack(spacing: 4) {
            PlayerScrubber()
            buttons
        }
        .padding(.horizontal, 22)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .foregroundStyle(.white)
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30)
                .fill(cover)
                .shadow(color: .black.opacity(0.25), radius: 10, y: -3)
                .ignoresSafeArea(edges: .bottom)
        }
        .environment(\.colorScheme, .dark)
        .sheet(isPresented: $showSpeed) { SpeedSheet() }
    }

    private var buttons: some View {
        HStack {
            Button { showSpeed = true } label: {
                Text(TimeFormat.speed(player.rate)).font(.ui(.subheadline, .semibold).monospacedDigit())
                    .frame(width: 56, height: 40)
                    .glassEffect(.regular.interactive(), in: Capsule())
            }
            .accessibilityLabel("Speed")
            Spacer()
            Button { player.skipBackward() } label: {
                Image(systemName: "gobackward.\(Int(skipBack))").font(.system(size: 26))
            }
            .accessibilityLabel("Back \(Int(skipBack)) seconds")
            Spacer()
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 28))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 60, height: 60)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Spacer()
            Button { player.skipForward() } label: {
                Image(systemName: "goforward.\(Int(skipForward))").font(.system(size: 26))
            }
            .accessibilityLabel("Forward \(Int(skipForward)) seconds")
            Spacer()
            SleepTimerButton().frame(width: 56)
        }
        .buttonStyle(.plain)
    }
}

/// Look, text size and language of the reader, behind "Aa".
struct ReaderOptionsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("read.theme") private var theme = ReaderTheme.paper
    @AppStorage("read.size") private var size: Double = 19
    @AppStorage("read.highlight") private var highlights = true
    @AppStorage("read.follow") private var follows = true
    @AppStorage("read.keepAwake") private var keepAwake = true
    @State private var picksFile = false
    private var readAlong: ReadAlong { .shared }

    var body: some View {
        NavigationStack {
            Form {
                look
                behaviour
                ebook
            }
            .navigationTitle("Reading")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.epub]) { result in
            guard case .success(let url) = result else { return }
            Task { await readAlong.importEbook(from: url) }
        }
    }

    private var look: some View {
        Section("Page") {
            Picker("Colour", selection: $theme) {
                ForEach(ReaderTheme.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack(spacing: 14) {
                Text("A").font(.system(size: 13))
                Slider(value: $size, in: 15...30, step: 1).accessibilityLabel("Text size")
                Text("A").font(.system(size: 26))
            }
        }
    }

    private var behaviour: some View {
        Section {
            Toggle("Highlight the sentence", isOn: $highlights)
            Toggle("Turn pages with the audio", isOn: $follows)
            Toggle("Keep screen on", isOn: $keepAwake)
            Picker("Spoken language", selection: Binding(get: { readAlong.language }, set: { readAlong.setLanguage($0) })) {
                ForEach(ReadAlong.languages, id: \.code) { Text($0.name).tag($0.code) }
            }
        } footer: {
            Text("Tap a sentence in the book, or a paragraph of the transcript, to play from there.")
        }
    }

    private var ebook: some View {
        Section("Ebook") {
            Button(readAlong.ebook == nil ? "Add Ebook\u{2026}" : "Replace Ebook\u{2026}") { picksFile = true }
            if readAlong.ebook != nil {
                Button("Remove Ebook", role: .destructive) { readAlong.removeEbook() }
            }
            if let problem = readAlong.importError { Text(problem).foregroundStyle(.secondary) }
        }
    }
}
