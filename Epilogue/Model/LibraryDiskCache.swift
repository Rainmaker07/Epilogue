import Foundation

/// Keeps the last Plex responses on disk so the whole collection can be browsed offline.
/// Responses are stored as the raw JSON Plex sent, and decoded again with the normal models.
enum LibraryDiskCache {
    private static let folder: URL = {
        #if os(tvOS)
        // Apple TV apps may only write to the caches folder.
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        let base = root.appendingPathComponent("Epilogue/Library", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    private static func file(_ name: String) -> URL {
        let safe = name.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }
        return folder.appendingPathComponent(String(safe) + ".json")
    }

    static func save(_ pages: [Data], name: String) {
        var out = Data("[".utf8)
        for (index, page) in pages.enumerated() {
            if index > 0 { out.append(Data(",".utf8)) }
            out.append(page)
        }
        out.append(Data("]".utf8))
        try? out.write(to: file(name), options: .atomic)
    }

    static func load(name: String) -> [PlexMetadata]? {
        guard let data = try? Data(contentsOf: file(name)),
              let pages = try? JSONDecoder().decode([PlexContainer<PlexMetadataList>].self, from: data)
        else { return nil }
        return pages.flatMap { $0.mediaContainer.metadata }
    }

    /// Same as `load`, but decodes on a background thread (song lists can be tens of thousands of items).
    static func loadAsync(name: String) async -> [PlexMetadata]? {
        await Task.detached(priority: .userInitiated) { load(name: name) }.value
    }

    static func exists(name: String) -> Bool {
        FileManager.default.fileExists(atPath: file(name).path)
    }

    static func clear() {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    static var byteCount: Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}
