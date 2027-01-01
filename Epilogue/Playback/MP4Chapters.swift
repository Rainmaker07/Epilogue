import Foundation

/// Reads chapter marks straight out of an M4B/MP4 file: the Nero "chpl" atom (what most audiobook tools write)
/// and QuickTime chapter text tracks. AVFoundation misses the first kind, which is why chapters could go missing.
/// Only the small "moov" box is downloaded (with ranged requests), never the audio.
enum MP4Chapters {
    private struct Box { var type: String; var start: Int64; var size: Int64; var headerSize: Int64 }

    static func read(url: URL) async -> [Chapter] {
        guard let source = Source(url: url), let moov = await findMoov(source) else { return [] }
        // The audio track's sample tables can be tens of MB: fetch only what chapters need.
        guard let bytes = await compactMoov(source, moov) else { return [] }
        let nero = chplChapters(in: bytes)
        // The first kind can't count past 255: longer books have the rest only in the second one.
        if let nero, nero.count < 255 { return nero }
        let track = await quickTimeChapters(moov: bytes, source: source)
        return track.count > (nero?.count ?? 0) ? track : nero ?? track
    }

    /// Reads moov's small boxes (udta, small tracks) and, from big tracks, only tkhd and tref.
    private static func compactMoov(_ source: Source, _ moov: Box) async -> [UInt8]? {
        var out: [UInt8] = []
        var offset = moov.start + moov.headerSize
        let end = moov.start + moov.size
        func header(_ at: Int64) async -> Box? {
            guard let data = await source.read(at, 16), data.count >= 8 else { return nil }
            let b = [UInt8](data)
            var size = Int64(be32(b, 0)); var head: Int64 = 8
            if size == 1, b.count >= 16 { size = Int64(be64(b, 8)); head = 16 }
            if size == 0 { size = end - at }
            guard size >= head else { return nil }
            return Box(type: String(bytes: b[4..<8], encoding: .isoLatin1) ?? "", start: at, size: size, headerSize: head)
        }
        var guardCount = 0
        while offset + 8 <= end, guardCount < 200 {
            guardCount += 1
            guard let box = await header(offset) else { break }
            defer { offset += box.size }
            switch box.type {
            case "udta" where box.size < 8_000_000:
                if let data = await source.read(box.start, Int(box.size)) { out += [UInt8](data) }
            case "trak":
                if box.size < 1_000_000 {
                    if let data = await source.read(box.start, Int(box.size)) { out += [UInt8](data) }
                } else {
                    var inner: [UInt8] = []
                    var p = box.start + box.headerSize
                    let trakEnd = box.start + box.size
                    var count = 0
                    while p + 8 <= trakEnd, count < 40 {
                        count += 1
                        guard let child = await header(p) else { break }
                        if (child.type == "tkhd" || child.type == "tref"), child.size < 65_536,
                           let data = await source.read(child.start, Int(child.size)) { inner += [UInt8](data) }
                        p += child.size
                    }
                    let total = UInt32(inner.count + 8)
                    out += [UInt8(total >> 24 & 255), UInt8(total >> 16 & 255), UInt8(total >> 8 & 255), UInt8(total & 255)]
                    out += Array("trak".utf8) + inner
                }
            default: break
            }
        }
        return out.isEmpty ? nil : out
    }

    // MARK: Locating moov

    private static func findMoov(_ source: Source) async -> Box? {
        var offset: Int64 = 0
        for _ in 0..<64 {
            guard let header = await source.read(offset, 16), header.count >= 8 else { return nil }
            let b = [UInt8](header)
            var size = Int64(be32(b, 0))
            let type = String(bytes: b[4..<8], encoding: .isoLatin1) ?? ""
            var headerSize: Int64 = 8
            if size == 1, b.count >= 16 { size = Int64(be64(b, 8)); headerSize = 16 }
            if size == 0 { size = max(0, source.length - offset) }
            guard size >= headerSize else { return nil }
            if type == "moov" { return Box(type: type, start: offset, size: size, headerSize: headerSize) }
            offset += size
            if source.length > 0, offset >= source.length { return nil }
        }
        return nil
    }

    // MARK: Nero chpl

    private static func chplChapters(in moov: [UInt8]) -> [Chapter]? {
        guard let udta = child(of: moov, range: 0..<moov.count, type: "udta"),
              let chpl = child(of: moov, range: udta, type: "chpl") else { return nil }
        var p = chpl.lowerBound
        guard p + 9 <= chpl.upperBound else { return nil }
        let version = moov[p]
        p += 4                                   // version + flags
        if version == 1 { p += 4 }               // reserved
        guard p < chpl.upperBound else { return nil }
        let count = Int(moov[p]); p += 1
        var marks: [(TimeInterval, String)] = []
        for _ in 0..<count {
            guard p + 9 <= chpl.upperBound else { break }
            let time = TimeInterval(be64(moov, p)) / 10_000_000   // 100 ns units
            p += 8
            let length = Int(moov[p]); p += 1
            guard p + length <= chpl.upperBound else { break }
            let title = String(bytes: moov[p..<(p + length)], encoding: .utf8) ?? ""
            p += length
            marks.append((time, title))
        }
        return build(marks)
    }

    private static func build(_ marks: [(TimeInterval, String)]) -> [Chapter]? {
        let sorted = marks.sorted { $0.0 < $1.0 }
        guard sorted.count > 1 else { return nil }
        return sorted.enumerated().map { index, mark in
            let end = index + 1 < sorted.count ? sorted[index + 1].0 : .greatestFiniteMagnitude
            return Chapter(id: index, title: mark.1.isEmpty ? "Chapter \(index + 1)" : mark.1, start: mark.0, end: end)
        }
    }

    // MARK: QuickTime chapter track (tref/chap -> text track samples)

    private static func quickTimeChapters(moov: [UInt8], source: Source) async -> [Chapter] {
        let traks = children(of: moov, range: 0..<moov.count, type: "trak")
        var chapterTrackID: UInt32?
        for trak in traks {
            if let tref = child(of: moov, range: trak, type: "tref"), let chap = child(of: moov, range: tref, type: "chap"),
               chap.count >= 4 { chapterTrackID = be32(moov, chap.lowerBound) }
        }
        guard let wanted = chapterTrackID else { return [] }
        for trak in traks {
            guard let tkhd = child(of: moov, range: trak, type: "tkhd"), tkhd.count >= 24 else { continue }
            let id = moov[tkhd.lowerBound] == 1 ? be32(moov, tkhd.lowerBound + 20) : be32(moov, tkhd.lowerBound + 12)
            guard id == wanted,
                  let mdia = child(of: moov, range: trak, type: "mdia"),
                  let mdhd = child(of: moov, range: mdia, type: "mdhd"),
                  let minf = child(of: moov, range: mdia, type: "minf"),
                  let stbl = child(of: moov, range: minf, type: "stbl"),
                  let stts = child(of: moov, range: stbl, type: "stts"),
                  let stsz = child(of: moov, range: stbl, type: "stsz"),
                  let stsc = child(of: moov, range: stbl, type: "stsc") else { continue }
            let timescale = Double(moov[mdhd.lowerBound] == 1 ? be32(moov, mdhd.lowerBound + 20) : be32(moov, mdhd.lowerBound + 12))
            guard timescale > 0 else { continue }

            // sample durations -> start times
            var starts: [Double] = []
            var t: UInt64 = 0
            let entries = Int(be32(moov, stts.lowerBound + 4))
            var p = stts.lowerBound + 8
            for _ in 0..<entries where p + 8 <= stts.upperBound {
                let n = Int(be32(moov, p)), d = UInt64(be32(moov, p + 4)); p += 8
                for _ in 0..<min(n, 100_000) { starts.append(Double(t) / timescale); t += d }
            }
            // sample sizes
            let fixed = Int(be32(moov, stsz.lowerBound + 4))
            let sampleCount = Int(be32(moov, stsz.lowerBound + 8))
            var sizes: [Int] = []
            if fixed > 0 { sizes = Array(repeating: fixed, count: sampleCount) } else {
                var q = stsz.lowerBound + 12
                for _ in 0..<sampleCount where q + 4 <= stsz.upperBound { sizes.append(Int(be32(moov, q))); q += 4 }
            }
            // chunk offsets
            var offsets: [Int64] = []
            if let co = child(of: moov, range: stbl, type: "stco") {
                let n = Int(be32(moov, co.lowerBound + 4)); var q = co.lowerBound + 8
                for _ in 0..<n where q + 4 <= co.upperBound { offsets.append(Int64(be32(moov, q))); q += 4 }
            } else if let co = child(of: moov, range: stbl, type: "co64") {
                let n = Int(be32(moov, co.lowerBound + 4)); var q = co.lowerBound + 8
                for _ in 0..<n where q + 8 <= co.upperBound { offsets.append(Int64(be64(moov, q))); q += 8 }
            }
            // samples-per-chunk
            var runs: [(first: Int, per: Int)] = []
            let runCount = Int(be32(moov, stsc.lowerBound + 4)); var r = stsc.lowerBound + 8
            for _ in 0..<runCount where r + 12 <= stsc.upperBound { runs.append((Int(be32(moov, r)), Int(be32(moov, r + 4)))); r += 12 }
            guard !offsets.isEmpty, !runs.isEmpty, !sizes.isEmpty else { continue }

            var samples: [(offset: Int64, size: Int)] = []
            for chunk in 0..<offsets.count where samples.count < sizes.count {
                let per = runs.last { $0.first <= chunk + 1 }?.per ?? 1
                var offset = offsets[chunk]
                for _ in 0..<per where samples.count < sizes.count {
                    let size = sizes[samples.count]
                    samples.append((offset, size))
                    offset += Int64(size)
                }
            }
            var marks: [(TimeInterval, String)] = []
            // Titles that lie close together in the file are fetched with one request.
            var first = 0
            while first < samples.count {
                let from = samples[first].offset
                var to = from + Int64(samples[first].size)
                var last = first
                while last + 1 < samples.count, samples[last + 1].offset >= to, samples[last + 1].offset - to < 65_536,
                      samples[last + 1].offset + Int64(samples[last + 1].size) - from < 524_288 {
                    last += 1
                    to = samples[last].offset + Int64(samples[last].size)
                }
                if to > from, to - from < 524_288, let data = await source.read(from, Int(to - from)) {
                    let block = [UInt8](data)
                    for sample in first...last {
                        let size = samples[sample].size
                        let at = Int(samples[sample].offset - from)
                        guard size > 2, size < 2000, at + size <= block.count else { continue }
                        let b = Array(block[at..<(at + size)])
                        let length = Int(b[0]) << 8 | Int(b[1])
                        guard length > 0, 2 + length <= b.count else { continue }
                        let text = String(bytes: b[2..<(2 + length)], encoding: .utf8)
                            ?? String(bytes: b[2..<(2 + length)], encoding: .utf16) ?? ""
                        marks.append((sample < starts.count ? starts[sample] : 0, text))
                    }
                }
                first = last + 1
            }
            return build(marks) ?? []
        }
        return []
    }

    // MARK: Box helpers

    private static func children(of b: [UInt8], range: Range<Int>, type: String) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var p = range.lowerBound
        while p + 8 <= range.upperBound {
            var size = Int(be32(b, p))
            let kind = String(bytes: b[(p + 4)..<(p + 8)], encoding: .isoLatin1) ?? ""
            var header = 8
            if size == 1, p + 16 <= range.upperBound { size = Int(be64(b, p + 8)); header = 16 }
            if size == 0 { size = range.upperBound - p }
            guard size >= header, p + size <= range.upperBound else { break }
            if kind == type { result.append((p + header)..<(p + size)) }
            p += size
        }
        return result
    }

    private static func child(of b: [UInt8], range: Range<Int>, type: String) -> Range<Int>? {
        // "meta" boxes carry 4 extra version bytes before their children; udta/chpl live under moov or moov/udta.
        children(of: b, range: range, type: type).first
    }

    private static func be32(_ b: [UInt8], _ i: Int) -> UInt32 {
        guard i + 4 <= b.count else { return 0 }
        return UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }

    private static func be64(_ b: [UInt8], _ i: Int) -> UInt64 {
        UInt64(be32(b, i)) << 32 | UInt64(be32(b, i + 4))
    }

    // MARK: Ranged reading (local file or Plex over HTTP)

    private final class Source {
        let url: URL
        var length: Int64 = 0
        init?(url: URL) { self.url = url
            if url.isFileURL { length = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0 }
        }

        func read(_ offset: Int64, _ count: Int) async -> Data? {
            guard count > 0 else { return nil }
            if url.isFileURL {
                guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
                defer { try? handle.close() }
                try? handle.seek(toOffset: UInt64(offset))
                return try? handle.read(upToCount: count)
            }
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.setValue("bytes=\(offset)-\(offset + Int64(count) - 1)", forHTTPHeaderField: "Range")
            for (key, value) in PlexHTTP.mediaHeaders { request.setValue(value, forHTTPHeaderField: key) }
            guard let (data, response) = try? await PlexHTTP.session.data(for: request),
                  let http = response as? HTTPURLResponse, http.statusCode == 206 || http.statusCode == 200 else { return nil }
            if length == 0, let range = http.value(forHTTPHeaderField: "Content-Range"),
               let total = range.split(separator: "/").last, let value = Int64(total) { length = value }
            return http.statusCode == 200 ? Data(data.dropFirst(Int(offset)).prefix(count)) : data
        }
    }
}
