import SwiftUI

/// How downloads in progress are shown; chosen under Settings, Downloads.
enum DownloadIndicatorStyle: String {
    case pill, ring
    static let key = "downloads.indicator"
}

/// A pill under the top bar, or a ring in it, while something is downloading. A tap opens the list.
struct DownloadIndicator: ViewModifier {
    @Environment(AppModel.self) private var model
    @AppStorage(DownloadIndicatorStyle.key) private var style = DownloadIndicatorStyle.pill
    @State private var showList = false

    private var isShown: Bool {
        let downloads = model.downloads
        return !downloads.active.isEmpty || !downloads.newFailures.isEmpty || downloads.showsTick
    }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if isShown, style == .pill {
                    DownloadPill { showList = true }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                }
            }
            .toolbar {
                if isShown, style == .ring {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showList = true } label: { ring }
                            .accessibilityLabel(spoken)
                    }
                }
            }
            .sheet(isPresented: $showList) { DownloadsSheet() }
    }

    private var ring: some View {
        let downloads = model.downloads
        return DownloadRing(progress: overall, failed: failed) {
            if !downloads.active.isEmpty {
                Text("\(downloads.active.count)").font(.ui(.caption2, .bold)).monospacedDigit()
            } else {
                Image(systemName: failed ? "exclamationmark" : "checkmark").font(.system(size: 11, weight: .bold))
            }
        }
        .frame(width: 26, height: 26)
    }

    private var failed: Bool { model.downloads.active.isEmpty && !model.downloads.newFailures.isEmpty }

    private var overall: Double {
        let active = model.downloads.active
        guard !active.isEmpty else { return 1 }
        return active.values.reduce(0, +) / Double(active.count)
    }

    private var spoken: String {
        if !model.downloads.active.isEmpty {
            return "\(model.downloads.active.count) downloading, \(Int(overall * 100)) percent"
        }
        return failed ? "A download didn't finish" : "Downloads finished"
    }
}

private struct DownloadRing<Middle: View>: View {
    let progress: Double
    let failed: Bool
    @ViewBuilder let middle: () -> Middle

    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.18), lineWidth: 3)
            Circle()
                .trim(from: 0, to: failed ? 1 : progress)
                .stroke(failed ? Color.red : Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            middle()
        }
    }
}

/// What's downloading now, how far it is, and a button to cancel it.
private struct DownloadPill: View {
    let open: () -> Void
    @Environment(AppModel.self) private var model

    /// The one shown before stays while it's running, so the pill doesn't jump between titles.
    @State private var pinned: String?

    private var current: String? {
        let active = model.downloads.active
        if let pinned, (active[pinned] ?? 0) > 0 { return pinned }
        return active.keys.sorted().max { active[$0] ?? 0 < active[$1] ?? 0 }
    }

    var body: some View {
        let downloads = model.downloads
        let key = current ?? downloads.newFailures.sorted().first ?? downloads.justFinished.first
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 12) {
                    if let key { DownloadArt(key: key, size: 36) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(key.map { downloads.title(for: $0) } ?? "Downloads")
                            .font(.ui(.subheadline, .semibold))
                            .lineLimit(2)
                        Text(subtitle)
                            .font(.ui(.caption))
                            .foregroundStyle(current == nil && !downloads.newFailures.isEmpty ? Color.red : .secondary)
                            .lineLimit(1)
                        if let current {
                            ProgressView(value: downloads.active[current] ?? 0)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let current {
                Button { downloads.cancel(current) } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).frame(width: 34, height: 34)
                        .background(.primary.opacity(0.1), in: Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel("Cancel download")
            } else {
                Image(systemName: downloads.newFailures.isEmpty ? "checkmark" : "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 34, height: 34)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .glassEffect(.regular, in: Capsule())
        .onChange(of: current, initial: true) { pinned = current }
    }

    private var subtitle: String {
        let downloads = model.downloads
        if let current {
            let others = downloads.active.count - 1
            let text = downloads.progressText(current)
            return others > 0 ? "\(text) · \(others) more" : text
        }
        return downloads.newFailures.isEmpty ? "Downloaded" : "Didn't finish. Tap to see why."
    }
}

/// The cover of what's being downloaded, or a note for a single song.
private struct DownloadArt: View {
    let key: String
    let size: CGFloat
    @Environment(AppModel.self) private var model

    var body: some View {
        if let cover {
            CoverView(url: model.imageURL(cover.thumb, size: 200), title: cover.title, cornerRadius: 8)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "music.note")
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .background(.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    private var cover: (thumb: String?, title: String)? {
        if let book = model.book(key: key) { return (book.thumb, book.title) }
        let id = String(key.split(separator: ":").last ?? "")
        if key == model.music.albumKey(id), let album = model.music.album(id) { return (album.thumb, album.title) }
        if key == model.music.playlistKey(id), let playlist = model.music.playlist(id) {
            return (playlist.composite ?? playlist.thumb, playlist.title)
        }
        return nil
    }
}

/// Everything on its way, what didn't finish and what has just arrived.
private struct DownloadsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let downloads = model.downloads
        let active = downloads.active.keys.sorted { downloads.title(for: $0).localizedStandardCompare(downloads.title(for: $1)) == .orderedAscending }
        NavigationStack {
            List {
                if !active.isEmpty {
                    Section("Downloading") {
                        ForEach(active, id: \.self) { key in
                            row(key, detail: downloads.progressText(key), progress: downloads.active[key]) {
                                button("xmark", "Cancel download") { downloads.cancel(key) }
                            }
                        }
                    }
                }
                if !downloads.failedKeys.isEmpty {
                    Section("Didn't Finish") {
                        ForEach(downloads.failedKeys, id: \.self) { key in
                            row(key, detail: downloads.failures[key] ?? "", isError: true) {
                                if downloads.canRetry(key) {
                                    button("arrow.clockwise", "Try again") { downloads.retry(key) }
                                } else {
                                    button("xmark", "Remove") { downloads.cancel(key) }
                                }
                            }
                            .swipeActions { Button("Remove", role: .destructive) { downloads.cancel(key) } }
                        }
                    }
                }
                if !downloads.justFinished.isEmpty {
                    Section("Just Finished") {
                        ForEach(downloads.justFinished, id: \.self) { key in
                            row(key, detail: DownloadsView.size(downloads.entries[key]?.bytes ?? 0)) {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor).frame(width: 32)
                            }
                        }
                    }
                }
                Section {
                    NavigationLink("All Downloads") { DownloadsView() }
                }
            }
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !active.isEmpty {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel All") { for key in active { downloads.cancel(key) } }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onChange(of: downloads.newFailures, initial: true) { downloads.seenFailures() }
        }
        .presentationDetents([.medium, .large])
    }

    private func row<Trailing: View>(
        _ key: String, detail: String, progress: Double? = nil, isError: Bool = false,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 12) {
            DownloadArt(key: key, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.downloads.title(for: key)).font(.ui(.subheadline, .semibold)).lineLimit(2)
                Text(detail).font(.ui(.caption)).foregroundStyle(isError ? Color.red : .secondary)
                if let progress { ProgressView(value: progress) }
            }
            Spacer(minLength: 0)
            trailing()
        }
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .bold)).frame(width: 32, height: 32)
                .background(.primary.opacity(0.1), in: Circle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
    }
}
