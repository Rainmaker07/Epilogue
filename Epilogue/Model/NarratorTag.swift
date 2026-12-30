import AVFoundation

/// Audiobooks keep the narrator in the file's composer tag.
enum NarratorTag {
    /// Nil when the file couldn't be opened; empty when it names nobody.
    static func read(url: URL, mimeType: String?) async -> [String]? {
        let asset = PlexStreamLoader.makeAsset(url: url, mime: mimeType)
        guard let formats = try? await asset.load(.availableMetadataFormats) else { return nil }
        for format in formats {
            guard let items = try? await asset.loadMetadata(for: format) else { continue }
            for item in items {
                let identifier = item.identifier?.rawValue.lowercased() ?? ""
                guard identifier.hasSuffix("©wrt") || identifier.hasSuffix("/tcom") || identifier.contains("composer"),
                      let value = try? await item.load(.stringValue) else { continue }
                let names = value
                    .replacingOccurrences(of: " & ", with: ";")
                    .replacingOccurrences(of: " and ", with: ";")
                    .split(separator: ";")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !names.isEmpty { return names }
            }
        }
        return []
    }
}
