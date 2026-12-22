import AVKit
import SwiftUI
import CryptoKit
import UIKit

// MARK: - Text

/// One line of text. If it doesn't fit, it scrolls past instead of being cut off.
struct MarqueeText: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 0
    private let gap: CGFloat = 40

    init(_ text: String) { self.text = text }

    var body: some View {
        // The hidden copy gives the line its height and takes whatever width there is.
        Text(text).lineLimit(1).hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                if reduceMotion {
                    Text(text).lineLimit(1)
                } else {
                    ViewThatFits(in: .horizontal) {
                        Text(text).lineLimit(1)
                        scrolling
                    }
                }
            }
            .clipped()
            .accessibilityElement()
            .accessibilityLabel(text)
    }

    private var scrolling: some View {
        HStack(spacing: gap) {
            Text(text).fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            Text(text).fixedSize()
        }
        .keyframeAnimator(initialValue: CGFloat.zero, repeating: width > 0) { content, x in
            content.offset(x: x)
        } keyframes: { _ in
            // Rest at the start, then move until the second copy sits where the first one was.
            LinearKeyframe(0, duration: 2)
            LinearKeyframe(-(width + gap), duration: Double(width + gap) / 30)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(text)
    }
}

// MARK: - Images

/// Loads images through memory, then a persistent disk cache, then the network. Pictures that have been seen once stay available offline.
actor ImagePipeline {
    static let shared = ImagePipeline()
    static let enabledKey = "cache.images"
    static let sizeCap: Int64 = 8 << 30
    private static let buckets = [256, 512, 1024]

    // NSCache is safe to use from any thread.
    nonisolated(unsafe) private let cache = NSCache<NSURL, UIImage>()
    private var inflight: [URL: Task<UIImage?, Never>] = [:]
    private let folder: URL

    init() {
        cache.countLimit = 400
        cache.totalCostLimit = 200 << 20
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Epilogue/Images", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        folder = base
    }

    /// A picture that's already in memory, available without waiting.
    nonisolated func inMemory(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    private var diskEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    /// Identity of a picture independent of host, token and size.
    private func identity(_ url: URL) -> (id: String, width: Int)? {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let source = items.first(where: { $0.name == "url" })?.value else { return nil }
        let width = Int(items.first(where: { $0.name == "width" })?.value ?? "") ?? 0
        let digest = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
        return (digest, width)
    }

    private func fileURL(_ id: String, _ width: Int) -> URL {
        folder.appendingPathComponent("\(id)-\(width)")
    }

    func image(for url: URL) async -> UIImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        if let running = inflight[url] { return await running.value }
        let task = Task<UIImage?, Never> { await load(url) }
        inflight[url] = task
        let image = await task.value
        inflight[url] = nil
        if let image { cache.setObject(image, forKey: url as NSURL, cost: Int(image.size.width * image.size.height * 4)) }
        return image
    }

    private func load(_ url: URL) async -> UIImage? {
        let key = identity(url)
        if diskEnabled, let key {
            if let image = await Self.readDisk(fileURL(key.id, key.width)) { return await image.byPreparingForDisplay() ?? image }
            // A bigger copy of the same picture is already on disk: use it right away, scaled down. No waiting.
            for width in Self.buckets where width > key.width {
                if let image = await Self.readDisk(fileURL(key.id, width)) {
                    let side = CGFloat(max(key.width, 1))
                    return await image.byPreparingThumbnail(ofSize: CGSize(width: side, height: side)) ?? image
                }
            }
        }
        if NetworkMonitor.isOnlineNow {
            if let data = try? await PlexHTTP.send(URLRequest(url: url)), let image = UIImage(data: data) {
                if diskEnabled, let key { writeDisk(data, key.id, key.width) }
                return await image.byPreparingForDisplay() ?? image
            }
        }
        // Offline or failed: any size of the same picture is better than none.
        if diskEnabled, let key {
            for width in Self.buckets where width < key.width {
                if let image = await Self.readDisk(fileURL(key.id, width)) { return await image.byPreparingForDisplay() ?? image }
            }
        }
        return nil
    }

    /// Runs outside the actor, so covers load side by side instead of one after another.
    nonisolated private static func readDisk(_ file: URL) async -> UIImage? {
        guard let data = try? Data(contentsOf: file), let image = UIImage(data: data) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return image
    }

    private func writeDisk(_ data: Data, _ id: String, _ width: Int) {
        try? data.write(to: fileURL(id, width), options: .atomic)
    }

    func isCached(_ url: URL) -> Bool {
        guard let key = identity(url) else { return false }
        return FileManager.default.fileExists(atPath: fileURL(key.id, key.width).path)
    }

    /// Saves a picture to disk without decoding it (used for ahead-of-time downloads).
    func fetchToDisk(_ url: URL) async {
        guard let key = identity(url), NetworkMonitor.isOnlineNow, !isCached(url) else { return }
        if let data = try? await PlexHTTP.send(URLRequest(url: url)), UIImage(data: data) != nil {
            writeDisk(data, key.id, key.width)
        }
    }

    /// Downloads pictures ahead of time, a few at a time, so they're there offline.
    func prefetch(_ urls: [URL]) async {
        guard diskEnabled else { return }
        let pending = urls.filter { !isCached($0) }
        guard !pending.isEmpty else { return }
        var iterator = pending.makeIterator()
        await withTaskGroup(of: Void.self) { group in
            func next() {
                guard NetworkMonitor.isOnlineNow, let url = iterator.next() else { return }
                group.addTask { await ImagePipeline.shared.fetchToDisk(url) }
            }
            for _ in 0..<6 { next() }
            while await group.next() != nil { next() }
        }
        trim()
    }

    // MARK: Size management

    func byteCount() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    func trim() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        var entries = files.map { file -> (URL, Int64, Date) in
            let values = try? file.resourceValues(forKeys: Set(keys))
            return (file, Int64(values?.fileSize ?? 0), values?.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        guard total > Self.sizeCap else { return }
        entries.sort { $0.2 < $1.2 }
        for entry in entries where total > Self.sizeCap * 9 / 10 {
            try? FileManager.default.removeItem(at: entry.0)
            total -= entry.1
        }
    }

    func clear() {
        cache.removeAllObjects()
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
}

struct CoverView: View {
    let url: URL?
    var title: String = ""
    var cornerRadius: CGFloat = 10
    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                // A cover seen before shows right away, without a placeholder flashing while scrolling back.
                if let image = image ?? url.flatMap({ ImagePipeline.shared.inMemory($0) }) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    placeholder
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
            }
            .task(id: url) {
                guard let url else { image = nil; return }
                if let ready = ImagePipeline.shared.inMemory(url) { image = ready; return }
                let loaded = await ImagePipeline.shared.image(for: url)
                guard !Task.isCancelled else { return }     // the cover changed while this one was loading
                withAnimation(.easeOut(duration: 0.2)) { image = loaded }
            }
    }

    private var placeholder: some View {
        LinearGradient(
            colors: [Color(red: 0.23, green: 0.20, blue: 0.28), Color(red: 0.12, green: 0.11, blue: 0.15)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
        .overlay {
            VStack(spacing: 6) {
                Image(systemName: "book.closed.fill")
                    .font(.title2)
                if !title.isEmpty {
                    Text(title)
                        .font(.system(.caption, design: .serif).weight(.semibold))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 8)
                }
            }
            .foregroundStyle(.white.opacity(0.6))
        }
    }
}

struct AuthorAvatar: View {
    let url: URL?
    let name: String
    var size: CGFloat = 48
    @State private var image: UIImage?

    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [.accentColor.opacity(0.7), .accentColor.opacity(0.35)], startPoint: .top, endPoint: .bottom))
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Text(initials)
                        .font(.system(size: size * 0.38, weight: .semibold, design: .serif))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .task(id: url) {
                guard let url else { return }
                let loaded = await ImagePipeline.shared.image(for: url)
                if !Task.isCancelled { image = loaded }
            }
    }

    private var initials: String {
        name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
    }
}

// MARK: - Branding

struct BrandBackground: View {
    var body: some View {
        MeshGradient(
            width: 3, height: 3,
            points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.65, 0.45], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ],
            colors: [
                Color(red: 0.10, green: 0.08, blue: 0.14), Color(red: 0.16, green: 0.11, blue: 0.20), Color(red: 0.08, green: 0.07, blue: 0.11),
                Color(red: 0.30, green: 0.17, blue: 0.10), Color(red: 0.52, green: 0.30, blue: 0.14), Color(red: 0.18, green: 0.11, blue: 0.16),
                Color(red: 0.06, green: 0.05, blue: 0.08), Color(red: 0.14, green: 0.09, blue: 0.10), Color(red: 0.05, green: 0.05, blue: 0.07),
            ]
        )
        .ignoresSafeArea()
    }
}

struct AppMark: View {
    var size: CGFloat = 96

    var body: some View {
        Image(systemName: "book.pages.fill")
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .glassEffect(.regular.tint(Color.accentColor.opacity(0.55)), in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
    }
}

/// Blurred cover art used behind the player and book pages.
struct ArtworkBackdrop: View {
    let url: URL?
    var dim: Double = 0.45

    var body: some View {
        ZStack {
            Color.black
            CoverView(url: url, cornerRadius: 0)
                .scaleEffect(1.6)
                .blur(radius: 70)
                .opacity(0.9)
            Color.black.opacity(dim)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Layout helpers

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct ChipList: View {
    let items: [String]
    var route: ((String) -> Route)?

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(items, id: \.self) { item in
                if let route {
                    NavigationLink(value: route(item)) { chip(item) }
                        .buttonStyle(.plain)
                } else {
                    chip(item)
                }
            }
        }
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassEffect(.regular.interactive(), in: Capsule())
    }
}

/// Editable list of tags shown as chips.
struct TokenEditor: View {
    let placeholder: String
    @Binding var tokens: [String]
    @State private var input = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !tokens.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(tokens, id: \.self) { token in
                        HStack(spacing: 4) {
                            Text(token)
                            Button {
                                tokens.removeAll { $0 == token }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                    }
                }
            }
            TextField(placeholder, text: $input)
                .focused($focused)
                .submitLabel(.done)
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { commit() }
                }
        }
        .padding(.vertical, 2)
    }

    private func commit() {
        let parts = input.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        for part in parts where !tokens.contains(part) { tokens.append(part) }
        input = ""
    }
}

struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = UIColor.tintColor
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

// MARK: - Navigation

struct RouteDestination: View {
    let route: Route

    var body: some View {
        switch route {
        case .book(let id): BookDetailView(bookID: id)
        case .author(let id): AuthorDetailView(authorID: id)
        case .series(let name): SeriesDetailView(name: name)
        case .collection(let name): FilteredBooksView(title: name, filter: .collection(name))
        case .genre(let name): FilteredBooksView(title: name, filter: .genre(name))
        case .narrator(let name): FilteredBooksView(title: name, filter: .narrator(name))
        case .homeList(let section): HomeListView(section: section)
        case .bookPlaylist(let name): SeriesDetailView(name: name, playlist: true)
        }
    }
}

extension View {
    func withRoutes() -> some View {
        navigationDestination(for: Route.self) { RouteDestination(route: $0) }
    }
}


/// Shown at the top of a screen while there is no connection.
struct OfflineBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.isOnline {
            Label("Offline — showing your saved library", systemImage: "icloud.slash")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
        }
    }
}
