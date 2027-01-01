import Foundation
import Observation

/// The text that goes with the audiobook being read along to: its ebook, if one was added, and the
/// transcript of the parts listened to. The transcript is made in two-minute blocks, from where you are
/// onwards, and kept so each block is only done once.
@MainActor
@Observable
final class ReadAlong {
    static let shared = ReadAlong()

    enum Status: Equatable {
        case idle
        case loadingLanguage
        case listening
        case failed(String)
    }

    /// The files of the book, as far as they are on this device.
    struct Source: Sendable {
        var url: URL
        var start: TimeInterval
        var duration: TimeInterval
    }

    static let languages: [(code: String, name: String)] = [
        ("en-US", "English (US)"), ("en-GB", "English (UK)"), ("de-DE", "German")
    ]
    static let blockLength: TimeInterval = 120
    /// How many blocks beyond the current one are written down ahead of time.
    private static let ahead = 2

    private(set) var status = Status.idle
    private(set) var ebook: EbookText?
    private(set) var isOpening = false
    /// Why the last chosen ebook couldn't be opened.
    var importError: String?
    private(set) var language = "en-US"
    private(set) var paragraphs: [TranscriptParagraph] = []
    private(set) var timeline = AudioTextMap()

    @ObservationIgnored private var key = ""
    @ObservationIgnored private var matcher: TextMatcher?
    @ObservationIgnored private var blocks: [Int: [TimedWord]] = [:]
    @ObservationIgnored private var anchors: [Int: [TextAnchor]] = [:]
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var workingOn: Int?
    @ObservationIgnored private var generation = 0
    /// The transcript on screen covers the blocks around this one; a whole long book at once would be slow.
    @ObservationIgnored private var center = 0
    @ObservationIgnored private var lastShown = Date.distantPast

    private static let languagesKey = "read.languages"

    // MARK: Files

    private static func safe(_ key: String) -> String {
        String(key.map { $0.isLetter || $0.isNumber ? $0 : "_" })
    }

    private static func folder(_ name: String) -> URL {
        let url = AppFiles.directory.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func ebookURL(_ key: String) -> URL {
        folder("Ebooks").appendingPathComponent("\(safe(key)).epub")
    }

    private var transcriptFolder: URL {
        Self.folder("Transcripts/\(Self.safe(key))-\(language)")
    }

    static func hasEbook(_ key: String) -> Bool {
        FileManager.default.fileExists(atPath: ebookURL(key).path)
    }

    // MARK: Opening

    /// `suggestion` is the language of the book, used until one is chosen.
    func open(_ newKey: String, suggestion: String?) async {
        let chosen = (UserDefaults.standard.dictionary(forKey: Self.languagesKey) as? [String: String])?[newKey]
        let wanted = chosen ?? Self.language(for: suggestion)
        guard newKey != key || wanted != language else { return }
        stop()
        generation += 1
        let opening = generation
        key = newKey
        language = wanted
        status = .idle
        importError = nil
        ebook = nil
        matcher = nil
        loadBlocks()

        let url = Self.ebookURL(newKey)
        guard FileManager.default.fileExists(atPath: url.path) else {
            isOpening = false
            return
        }
        isOpening = true
        let loaded = await Task.detached { Self.load(url) }.value
        guard opening == generation else { return }
        isOpening = false
        switch loaded {
        case .success(let result):
            ebook = result.0
            matcher = result.1
            rematch()
        case .failure(let error):
            importError = error.localizedDescription
        }
    }

    nonisolated private static func load(_ url: URL) -> Result<(EbookText, TextMatcher), Error> {
        Result {
            let book = try EPUB.read(Data(contentsOf: url))
            return (book, TextMatcher(words: book.words))
        }
    }

    private static func language(for suggestion: String?) -> String {
        let text = (suggestion ?? "").lowercased()
        if text.hasPrefix("de") || text.hasPrefix("ger") { return "de-DE" }
        return "en-US"
    }

    func setLanguage(_ code: String) {
        guard code != language, !key.isEmpty else { return }
        var all = UserDefaults.standard.dictionary(forKey: Self.languagesKey) as? [String: String] ?? [:]
        all[key] = code
        UserDefaults.standard.set(all, forKey: Self.languagesKey)
        stop()
        language = code
        status = .idle
        loadBlocks()
        rematch()
    }

    // MARK: The ebook

    /// Takes a copy of a file picked in the Files app.
    func importEbook(from picked: URL) async {
        let target = key
        guard !target.isEmpty else { return }
        importError = nil
        isOpening = true
        let destination = Self.ebookURL(target)
        let loaded = await Task.detached { () -> Result<(EbookText, TextMatcher), Error> in
            let scoped = picked.startAccessingSecurityScopedResource()
            defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
            return Result {
                // Read through the coordinator, so a file still in iCloud or on a server is fetched first.
                var data: Data?
                var problem: NSError?
                NSFileCoordinator().coordinate(readingItemAt: picked, options: [], error: &problem) { url in
                    data = try? Data(contentsOf: url)
                }
                guard let data else { throw problem ?? EPUB.Failure(message: "The file couldn't be read.") }
                let book = try EPUB.read(data)
                try data.write(to: destination, options: .atomic)
                return (book, TextMatcher(words: book.words))
            }
        }.value
        guard target == key else { return }
        isOpening = false
        switch loaded {
        case .success(let result):
            ebook = result.0
            matcher = result.1
            rematch()
        case .failure(let error):
            importError = error.localizedDescription
        }
    }

    func removeEbook() {
        try? FileManager.default.removeItem(at: Self.ebookURL(key))
        ebook = nil
        matcher = nil
        rematch()
    }

    // MARK: Listening

    /// Called while the reader is on screen: writes down the current block and the next ones.
    func listen(at position: TimeInterval, sources: [Source], duration: TimeInterval) {
        if case .failed = status { return }
        guard !key.isEmpty, !sources.isEmpty else { return }
        let total = sources.map { $0.start + $0.duration }.max() ?? 0
        let current = Int(max(0, position) / Self.blockLength)
        if abs(current - center) > 10 {
            center = current
            rebuild()
        }
        let wanted = (current...(current + Self.ahead)).filter {
            Double($0) * Self.blockLength < total - 1 && blocks[$0] == nil && Self.isHere(block: $0, sources: sources, duration: duration)
        }
        guard let next = wanted.first else {
            if worker == nil { status = .idle }
            return
        }
        // After a jump, what is being written down may no longer be needed.
        if let workingOn, workingOn < current || workingOn > current + Self.ahead { stop() }
        guard worker == nil else { return }
        start(block: next, sources: sources)
    }

    /// Whether all the audio of a block is on this device. One with a file missing is left for later,
    /// or it would be saved as empty or half written for good.
    nonisolated static func isHere(block: Int, sources: [Source], duration: TimeInterval) -> Bool {
        let from = Double(block) * blockLength
        let to = min(from + blockLength, duration)
        let covered = sources.reduce(0) { $0 + max(0, min(to, $1.start + $1.duration) - max(from, $1.start)) }
        return covered >= to - from - 2
    }

    func stop() {
        worker?.cancel()
        worker = nil
        if let workingOn, blocks[workingOn] == nil { anchors[workingOn] = nil }
        workingOn = nil
    }

    /// Tries again after a failure.
    func retry() {
        status = .idle
    }

    private func start(block: Int, sources: [Source]) {
        workingOn = block
        let job = (key: key, language: language)
        worker = Task { [weak self] in
            do {
                let locale = try await Transcriber.prepare(job.language) { [weak self] in
                    await self?.setStatus(.loadingLanguage, for: job)
                }
                await self?.setStatus(.listening, for: job)
                let from = Double(block) * Self.blockLength
                let to = from + Self.blockLength
                var words: [TimedWord] = []
                for source in sources where source.start < to && source.start + source.duration > from {
                    let local = max(0, from - source.start)
                    let length = min(source.duration, to - source.start) - local
                    guard length > 0.5 else { continue }
                    let earlier = words
                    words += try await Transcriber.words(
                        url: source.url, start: local, duration: length, offset: source.start + local, locale: locale
                    ) { [weak self] partial in
                        await self?.show(earlier + partial, block: block, for: job)
                    }
                }
                try Task.checkCancellation()
                self?.finish(words, block: block, for: job)
            } catch {
                // Stopping it is not a failure, whatever error that ends up as.
                if !Task.isCancelled { self?.fail(error, for: job) }
            }
        }
    }

    private typealias Job = (key: String, language: String)

    private func isCurrent(_ job: Job) -> Bool { job.key == key && job.language == language }

    private func setStatus(_ new: Status, for job: Job) {
        if isCurrent(job) { status = new }
    }

    /// Words of a block that is still being written down.
    private func show(_ words: [TimedWord], block: Int, for job: Job) {
        // Results come in quicker than they need to be drawn.
        guard isCurrent(job), workingOn == block, Date().timeIntervalSince(lastShown) > 1 else { return }
        lastShown = Date()
        anchors[block] = matcher?.anchors(for: words) ?? []
        rebuild(adding: (block, words))
    }

    private func finish(_ words: [TimedWord], block: Int, for job: Job) {
        guard isCurrent(job) else { return }
        blocks[block] = words
        anchors[block] = matcher?.anchors(for: words) ?? []
        if let data = try? JSONEncoder().encode(words) {
            try? data.write(to: transcriptFolder.appendingPathComponent("\(block).json"), options: .atomic)
        }
        worker = nil
        workingOn = nil
        status = .idle
        rebuild()
    }

    private func fail(_ error: Error, for job: Job) {
        guard isCurrent(job) else { return }
        worker = nil
        workingOn = nil
        status = .failed(error.localizedDescription)
    }

    // MARK: What the reader shows

    private func loadBlocks() {
        blocks = [:]
        anchors = [:]
        let folder = transcriptFolder
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasSuffix(".json") {
            guard let number = Int(name.dropLast(5)),
                  let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
                  // An empty one may be from a file that wasn't downloaded yet: written down again.
                  let words = try? JSONDecoder().decode([TimedWord].self, from: data), !words.isEmpty else { continue }
            blocks[number] = words
        }
        rebuild()
    }

    private func rematch() {
        anchors = [:]
        if let matcher {
            for (number, words) in blocks { anchors[number] = matcher.anchors(for: words) }
        }
        rebuild()
    }

    private func rebuild(adding partial: (block: Int, words: [TimedWord])? = nil) {
        var all = blocks
        if let partial { all[partial.block] = partial.words }
        let near = all.keys.filter { abs($0 - center) <= 30 }.sorted()
        let words = near.flatMap { all[$0] ?? [] }
        paragraphs = TranscriptParagraph.group(words)
        timeline = AudioTextMap(anchors: anchors.values.flatMap { $0 })
    }

    /// Whether the part around `position` has been written down.
    func hasHeard(_ position: TimeInterval) -> Bool {
        blocks[Int(max(0, position) / Self.blockLength)] != nil
    }
}
