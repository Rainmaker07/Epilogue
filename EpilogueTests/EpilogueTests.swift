import XCTest
@testable import Epilogue

/// The parts where a mistake costs someone their place in a book.
@MainActor
final class ResumeTests: XCTestCase {
    private func track(minutes: Int, viewed: Int? = nil, offset: Int? = nil, count: Int? = nil) throws -> PlexMetadata {
        var json: [String: Any] = ["ratingKey": UUID().uuidString, "title": "Part", "duration": minutes * 60_000]
        json["lastViewedAt"] = viewed
        json["viewOffset"] = offset
        json["viewCount"] = count
        return try JSONDecoder().decode(PlexMetadata.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func record(_ position: TimeInterval, at seconds: TimeInterval, finished: Bool = false) -> ProgressRecord {
        ProgressRecord(position: position, duration: 7200, updatedAt: Date(timeIntervalSince1970: seconds), finished: finished)
    }

    func testNewBookStartsAtTheBeginning() throws {
        XCTAssertEqual(AppModel.resumePosition(tracks: [try track(minutes: 60)], record: nil), 0)
    }

    func testPlexPositionInTheSecondFile() throws {
        let tracks = [try track(minutes: 60, viewed: 100, count: 1), try track(minutes: 60, viewed: 200, offset: 90_000)]
        XCTAssertEqual(AppModel.resumePosition(tracks: tracks, record: nil), 3690)
    }

    func testFinishedFileMovesToTheNext() throws {
        let tracks = [try track(minutes: 60, viewed: 100, count: 1), try track(minutes: 60)]
        XCTAssertEqual(AppModel.resumePosition(tracks: tracks, record: nil), 3600)
    }

    func testTheNewestPositionWins() throws {
        let tracks = [try track(minutes: 120, viewed: 200, offset: 90_000)]
        XCTAssertEqual(AppModel.resumePosition(tracks: tracks, record: record(500, at: 300)), 500)
        XCTAssertEqual(AppModel.resumePosition(tracks: tracks, record: record(500, at: 100)), 90)
    }

    func testFinishedBookStartsOver() throws {
        let tracks = [try track(minutes: 120, viewed: 200, offset: 90_000)]
        XCTAssertEqual(AppModel.resumePosition(tracks: tracks, record: record(7100, at: 300, finished: true)), 0)
        XCTAssertEqual(AppModel.resumePosition(tracks: tracks, record: record(7198, at: 300)), 0)
    }
}

@MainActor
final class SyncTests: XCTestCase {
    func testNewerProgressFromAnotherDeviceWins() throws {
        let store = ProgressStore()
        let key = "test:\(UUID().uuidString)"
        defer { store.remove(key) }
        store.update(key, position: 100, duration: 1000, date: Date(timeIntervalSince1970: 1000))
        func remote(_ position: TimeInterval, _ date: TimeInterval) throws -> Data {
            try JSONEncoder().encode([key: ProgressRecord(position: position, duration: 1000, updatedAt: Date(timeIntervalSince1970: date))])
        }
        XCTAssertFalse(store.merge(try remote(50, 900)))
        XCTAssertEqual(store.record(for: key)?.position, 100)
        XCTAssertTrue(store.merge(try remote(300, 1100)))
        XCTAssertEqual(store.record(for: key)?.position, 300)
    }

    func testListeningAgainKeepsTheDayABookWasFinished() {
        let store = ProgressStore()
        let key = "test:\(UUID().uuidString)"
        defer { store.remove(key) }
        let finished = Date(timeIntervalSince1970: 1000)
        store.update(key, position: 1000, duration: 1000, finished: true, date: finished)
        store.update(key, position: 20, duration: 1000, date: Date(timeIntervalSince1970: 5000))
        store.update(key, position: 1000, duration: 1000, finished: true, date: Date(timeIntervalSince1970: 9000))
        XCTAssertEqual(store.record(for: key)?.finishedOn, finished)
    }

    func testOnlyTheNewestPositionOfABookIsReported() {
        func progress(_ id: String, _ book: String) -> PlexReport { PlexReport(kind: .progress, machine: "m", id: id, book: book) }
        let finished = PlexReport(kind: .finished, machine: "m", id: "1", book: "a")
        var list: [PlexReport] = []
        for report in [progress("1", "a"), progress("9", "b"), finished, progress("2", "a")] { list = PlexReport.adding(report, to: list) }
        XCTAssertEqual(list.map(\.id), ["9", "1", "2"])
        XCTAssertEqual(list.map(\.kind), [.progress, .finished, .progress])
    }

    func testCloudDataSurvivesTheRoundTrip() {
        let small = Data("hello".utf8), large = Data(String(repeating: "audiobook ", count: 20_000).utf8)
        XCTAssertEqual(CloudCoder.pack(small), small)
        XCTAssertLessThan(CloudCoder.pack(large).count, large.count / 10)
        XCTAssertEqual(CloudCoder.unpack(CloudCoder.pack(large)), large)
        XCTAssertEqual(CloudCoder.unpack(small), small)
    }
}

final class ChapterTests: XCTestCase {
    private func box(_ type: String, _ body: [UInt8]) -> [UInt8] { bytes(UInt32(body.count + 8)) + Array(type.utf8) + body }
    private func bytes<T: FixedWidthInteger>(_ value: T) -> [UInt8] { withUnsafeBytes(of: value.bigEndian, Array.init) }

    func testChaptersFromAnAudiobookFile() async throws {
        let marks: [(UInt64, String)] = [(0, "Opening"), (90, "Kapitel für Zwei"), (600, "")]
        var body: [UInt8] = [1, 0, 0, 0, 0, 0, 0, 0, UInt8(marks.count)]
        for (seconds, title) in marks { body += bytes(seconds * 10_000_000) + [UInt8(title.utf8.count)] + Array(title.utf8) }
        let file = box("ftyp", Array("M4B 0000".utf8)) + box("mdat", [UInt8](repeating: 0, count: 5000)) + box("moov", box("udta", box("chpl", body)))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4b")
        try Data(file).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let chapters = await MP4Chapters.read(url: url).clamped(to: 700)
        XCTAssertEqual(chapters.map(\.title), ["Opening", "Kapitel für Zwei", "Chapter 3"])
        XCTAssertEqual(chapters.map(\.start), [0, 90, 600])
        XCTAssertEqual(chapters.last?.end, 700)
    }

    /// The other kind of chapter list: a hidden text track pointing at titles stored in the file.
    func testChapterTitlesFromATextTrack() async throws {
        let titles = ["Opening", "Two", "Far away"].map { title -> [UInt8] in bytes(UInt16(title.utf8.count)) + Array(title.utf8) }
        func list(_ values: [Int]) -> [UInt8] { values.flatMap { bytes(UInt32($0)) } }
        let ftyp = box("ftyp", Array("M4B 0000".utf8))
        // Two titles next to each other, and a third a long way further on.
        let gap = [UInt8](repeating: 0, count: 100_000)
        let mdat = box("mdat", titles[0] + titles[1] + gap + titles[2])
        let first = ftyp.count + 8
        let third = first + titles[0].count + titles[1].count + gap.count
        let audio = box("trak", box("tkhd", list([0, 0, 0, 1, 0, 0])) + box("tref", box("chap", list([2]))))
        let stbl = box("stbl", box("stts", list([0, 1, 3, 60_000])) +
                       box("stsz", list([0, 0, 3] + titles.map(\.count))) +
                       box("stsc", list([0, 2, 1, 2, 1, 2, 1, 1])) +
                       box("stco", list([0, 2, first, third])))
        let text = box("trak", box("tkhd", list([0, 0, 0, 2, 0, 0])) +
                       box("mdia", box("mdhd", list([0, 0, 0, 1000, 180_000])) + box("minf", stbl)))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4b")
        try Data(ftyp + mdat + box("moov", audio + text)).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let chapters = await MP4Chapters.read(url: url)
        XCTAssertEqual(chapters.map(\.title), ["Opening", "Two", "Far away"])
        XCTAssertEqual(chapters.map(\.start), [0, 60, 120])
    }

    func testAFileWithoutChapters() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4b")
        try Data(box("ftyp", [0, 0, 0, 0])).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let chapters = await MP4Chapters.read(url: url)
        XCTAssertTrue(chapters.isEmpty)
    }
}

final class PlaybackTests: XCTestCase {
    func testAnOlderSeekDoesNotEndTheNewest() {
        var seek = SeekState()
        let first = seek.begin(), second = seek.begin()
        seek.end(first)
        XCTAssertTrue(seek.isPending)
        XCTAssertFalse(seek.isSettled(playerTime: 10, target: 500, isPlaying: true))
        seek.end(second)
        XCTAssertFalse(seek.isPending)
    }

    func testOnlyLongPausesCountAsSilence() {
        var detector = SilenceDetector()
        XCTAssertNil(detector.add(level: 0.001, seconds: 0.3))
        XCTAssertNil(detector.add(level: 0.2, seconds: 0.1))
        XCTAssertNil(detector.add(level: 0.001, seconds: 0.3))
        XCTAssertEqual(detector.add(level: 0.001, seconds: 0.3), true)
        XCTAssertEqual(detector.add(level: 0.2, seconds: 0.1), false)
    }

    func testVoiceBoostHelpsSoftSpeechOnly() {
        XCTAssertGreaterThan(VoiceBooster.gain(for: 0.05), 2)
        XCTAssertEqual(VoiceBooster.gain(for: 0.9), 1, accuracy: 0.01)
        XCTAssertEqual(VoiceBooster.gain(for: 0.001), 1)
        XCTAssertLessThanOrEqual(VoiceBooster.limit(5), 1)
    }

    func testALongListFitsInAMessageToTheWatch() throws {
        let files = (0..<900).map { WatchDownload.File(id: "\($0)", url: "https://example.invalid/library/parts/\($0)/file.mp3?token=abcdef", name: "book-\($0).mp3", duration: 100) }
        let book = WatchDownload(
            id: "b", machine: "m", title: "", author: "", cover: nil, duration: 90_000, position: 0, positionDate: Date(), files: files,
            chapters: [], skipBack: 15, skipForward: 30, rate: 1
        )
        let data = try XCTUnwrap(WatchCoder.encode(book))
        XCTAssertLessThan(data.count, 60_000)
        XCTAssertEqual(WatchCoder.decode(WatchDownload.self, data), book)
    }

    func testEqualizerBoostNeverClips() {
        XCTAssertEqual(EQTapContext.preamp(for: [0, -6]), 1)
        XCTAssertEqual(EQTapContext.preamp(for: [12, 0]), 0.501, accuracy: 0.001)
        XCTAssertEqual(EQTapContext.limited(0.5), 0.5)
        XCTAssertLessThanOrEqual(EQTapContext.limited(3), 1)
        XCTAssertGreaterThanOrEqual(EQTapContext.limited(-3), -1)
    }

    func testPlacesInABookOnTheWatch() {
        let files = [1, 2, 3].map { WatchDownload.File(id: "\($0)", url: "", name: "\($0)", duration: 100) }
        let book = WatchDownload(
            id: "b", machine: "m", title: "", author: "", cover: nil, duration: 300, position: 0, positionDate: Date(), files: files,
            chapters: [WatchChapter(title: "A", start: 0, end: 150), WatchChapter(title: "B", start: 150, end: 300)],
            skipBack: 15, skipForward: 30, rate: 1
        )
        XCTAssertEqual(book.file(at: 0).index, 0)
        XCTAssertEqual(book.file(at: 100).index, 1)
        XCTAssertEqual(book.file(at: 250).time, 50)
        XCTAssertEqual(book.file(at: 999).index, 2)
        XCTAssertEqual(book.chapter(at: 149), 0)
        XCTAssertEqual(book.chapter(at: 150), 1)
    }
}

/// Server addresses typed by hand.
final class ServerAddressTests: XCTestCase {
    func testTypedAddresses() {
        XCTAssertEqual(PlexServer.address(from: " 192.168.1.20 ")?.absoluteString, "http://192.168.1.20:32400")
        XCTAssertEqual(PlexServer.address(from: "nas.local:1234/web")?.absoluteString, "http://nas.local:1234")
        XCTAssertEqual(PlexServer.address(from: "https://plex.example.com/")?.absoluteString, "https://plex.example.com")
        XCTAssertNil(PlexServer.address(from: ""))
        XCTAssertNil(PlexServer.address(from: "my server"))
        XCTAssertNil(PlexServer.address(from: "ftp://nas.local"))
    }
}

final class CoverColorTests: XCTestCase {
    private typealias Pixel = (r: Double, g: Double, b: Double)

    func testMostOfTheCoverWins() {
        let blue: Pixel = (0.35, 0.55, 0.85), red: Pixel = (0.8, 0.2, 0.15)
        var pixels = [Pixel](repeating: blue, count: 70)
        pixels.append(contentsOf: [Pixel](repeating: red, count: 30))
        let found = CoverColor.pick(pixels)
        XCTAssertEqual(found.hue, 0.6, accuracy: 0.06)
    }

    func testWhiteTextStaysReadable() {
        let white: Pixel = (1, 1, 1), yellow: Pixel = (1, 0.95, 0.2)
        let cyan: Pixel = (0.4, 0.9, 0.9), black: Pixel = (0, 0, 0)
        for pixel in [white, yellow, cyan, black] {
            let found = CoverColor.pick([Pixel](repeating: pixel, count: 16))
            XCTAssertLessThanOrEqual(found.luminance, CoverColor.brightest)
        }
    }
}

/// Reading along: the audio has to be found again in the ebook.
final class ReadAlongTests: XCTestCase {
    private let page = "<html><head><title>x</title></head><body><h1>The Carpet-Bag</h1><p>I stuffed a shirt or two into my old carpet-bag, tucked it under my arm, and started for Cape Horn and the Pacific. Quitting the good city of old Manhatto, I duly arrived in New&nbsp;Bedford. It was a Saturday night in December.</p></body></html>"

    private func book() -> EbookText {
        var book = EbookText()
        book.add(chapter: "The Carpet-Bag", paragraphs: EPUB.paragraphs(page))
        return book
    }

    func testPagesBecomeSentences() {
        let book = book()
        XCTAssertEqual(book.sentences.count, 4)     // the heading and three sentences
        XCTAssertEqual(book.sentences[3].text, "It was a Saturday night in December.")
    }

    func testHeardWordsAreFoundInTheBook() throws {
        let book = book()
        let heard = book.words.enumerated().map { index, word in
            TimedWord(text: index == 12 ? "wrong" : word, start: 60.0 + Double(index), end: 60.5 + Double(index))
        }
        let timeline = AudioTextMap(anchors: TextMatcher(words: book.words).anchors(for: heard))
        let word = try XCTUnwrap(timeline.word(at: 80))
        XCTAssertLessThanOrEqual(abs(word - 20), 1)
        let time = try XCTUnwrap(timeline.time(ofWord: 30))
        XCTAssertEqual(time, 90, accuracy: 1.5)
        XCTAssertNil(timeline.word(at: 4000))
    }

    func testOnlyStretchesWithAllTheirAudioAreWrittenDown() {
        let url = URL(fileURLWithPath: "/a")
        // The middle file of three isn't downloaded.
        let sources = [ReadAlong.Source(url: url, start: 0, duration: 200), ReadAlong.Source(url: url, start: 400, duration: 100)]
        XCTAssertTrue(ReadAlong.isHere(block: 0, sources: sources, duration: 500))
        XCTAssertFalse(ReadAlong.isHere(block: 1, sources: sources, duration: 500))
        XCTAssertFalse(ReadAlong.isHere(block: 2, sources: sources, duration: 500))
        XCTAssertTrue(ReadAlong.isHere(block: 4, sources: sources, duration: 500))
    }

    func testUnpackingAZip() {
        // "hello hello hello" packed the way zip files do it.
        let packed: [UInt8] = [0xCB, 0x48, 0xCD, 0xC9, 0xC9, 0x57, 0xC8, 0x40, 0x90, 0x00]
        XCTAssertEqual(Inflate.raw(packed, size: 17), Data("hello hello hello".utf8))
    }
}

/// Looking lyrics up online: only the same recording may be taken.
final class LyricsLookupTests: XCTestCase {
    private func record(_ duration: Double, synced: String? = nil, plain: String? = nil) -> LRCLIB.Record {
        LRCLIB.Record(duration: duration, instrumental: false, plainLyrics: plain, syncedLyrics: synced)
    }

    func testOnlyTheSameLengthIsTakenAndTimedLyricsComeFirst() {
        let records = [record(250, synced: "[00:01.00] other"), record(200, plain: "plain"), record(201, synced: "[00:01.00] timed")]
        XCTAssertEqual(LRCLIB.best(of: records, duration: 200)?.text, "[00:01.00] timed")
        XCTAssertNil(LRCLIB.best(of: records, duration: 120))
    }

    func testTitlesArriveAsWritten() {
        let url = LRCLIB.address("search", [("track_name", "Me + You & I")])
        XCTAssertEqual(url?.absoluteString, "https://lrclib.net/api/search?track_name=Me%20%2B%20You%20%26%20I")
    }
}

final class EqualizerTests: XCTestCase {
    func testGenresSuggestAPreset() {
        XCTAssertEqual(EQSuggestion.preset(forGenres: ["Pop Rock"]), "Rock")
        XCTAssertEqual(EQSuggestion.preset(forGenres: ["Hip-Hop/Rap"]), "Bass Boost")
        XCTAssertEqual(EQSuggestion.preset(forGenres: ["Something Else", "Classical"]), "Classical")
        XCTAssertNil(EQSuggestion.preset(forGenres: ["Something Else"]))
    }

    func testABalancedSoundNeedsNothingAndABoomyOneLessBass() {
        let typical: [Double] = [-1, 4, 4, 3, 2, 0, -2, -4, -7, -13]
        let balanced = typical.map { pow(10, $0 / 10) }
        XCTAssertEqual(EQSuggestion.gains(fromEnergy: balanced), [Float](repeating: 0, count: 10))
        var boomy = balanced
        boomy[1] *= 10
        XCTAssertLessThan(EQSuggestion.gains(fromEnergy: boomy)?[1] ?? 0, -2)
        XCTAssertNil(EQSuggestion.gains(fromEnergy: [Double](repeating: 0, count: 10)))
    }

    @MainActor func testASongsSettingBeatsItsAlbumsAndTheGeneralOne() throws {
        let name = "eq-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let eq = EQSettings(defaults: defaults)
        eq.playing(song: "1", album: "a")
        let general = [Float](repeating: 1, count: 10), album = [Float](repeating: 2, count: 10), song = [Float](repeating: 3, count: 10)
        eq.apply(general)
        XCTAssertEqual(eq.gains, general)
        eq.apply(album, scope: .album)
        eq.apply(song, scope: .song)
        XCTAssertEqual(eq.gains, song)
        XCTAssertEqual(eq.heardScope, .song)
        eq.playing(song: "2", album: "a")
        XCTAssertEqual(eq.gains, album)
        eq.playing(song: "3", album: "b")
        XCTAssertEqual(eq.gains, general)
        eq.playing(song: "1", album: "a")
        eq.removeOwn(.song)
        XCTAssertEqual(eq.gains, album)
    }
}

final class RelayTests: XCTestCase {
    func testOnlyAddressesPlexMarksAsRelayCount() throws {
        let name = "relay-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let json = #"[{"uri":"https://1-2-3-4.abc.plex.direct:8443","relay":true},{"uri":"https://5-6-7-8.abc.plex.direct:32400","relay":false}]"#
        PlexRelay.remember(try JSONDecoder().decode([PlexConnection].self, from: Data(json.utf8)), defaults: defaults)
        XCTAssertTrue(PlexRelay.isRelay(URL(string: "https://1-2-3-4.abc.plex.direct:8443/library/parts/1"), defaults: defaults))
        XCTAssertFalse(PlexRelay.isRelay(URL(string: "https://5-6-7-8.abc.plex.direct:32400"), defaults: defaults))
    }
}

final class NetworkSettingsTests: XCTestCase {
    /// With "local networking" set, iOS ignores "arbitrary loads" and blocks http to a VPN address such as Tailscale's.
    func testPlainHTTPIsAllowedEverywhere() throws {
        let security = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any])
        XCTAssertEqual(security["NSAllowsArbitraryLoads"] as? Bool, true)
        XCTAssertNil(security["NSAllowsLocalNetworking"])
    }
}
