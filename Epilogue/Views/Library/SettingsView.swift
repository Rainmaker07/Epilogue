import SwiftUI

/// The settings, sorted into a few pages. What a page is set to shows next to its name.
struct SettingsView: View {
    /// True when shown as a tab (no Done button).
    var embedded = false
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    SettingsLink("Listening Stats", "chart.bar.fill", .orange, value: today) { StatsView() }
                }
                Section {
                    SettingsLink("Playback", "play.fill", .blue) { PlaybackSettingsView() }
                    SettingsLink("Sleep Timer", "moon.fill", .indigo) { SleepSettingsView() }
                    SettingsLink("Appearance", "textformat", .pink, value: TypefaceSetting.shared.choice.name) { TypefaceSettingsView() }
                }
                Section {
                    SettingsLink("Downloads", "arrow.down", .green, value: model.downloads.summary) { DownloadsView() }
                    SettingsLink("Library & Metadata", "books.vertical.fill", .brown) { LibrarySettingsView() }
                    SettingsLink("iCloud Sync", "icloud.fill", .cyan, value: model.cloud.statusText) { CloudSettingsView() }
                }
                Section {
                    SettingsLink("Plex Account", "person.fill", .yellow, value: model.server?.name) { AccountSettingsView(close: { dismiss() }) }
                    SettingsLink("Connection & Help", "wifi", .gray) { ConnectionSettingsView() }
                } footer: {
                    Text("Epilogue \(PlexIdentity.version)")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 12)
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                if !embedded { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
        }
    }

    private var today: String {
        let seconds = model.stats.today() + model.stats.today(music: true)
        return seconds < 60 ? "" : "\(TimeFormat.duration(seconds)) today"
    }
}

/// A page of the settings: its icon, its name and what it's set to.
struct SettingsLink<Page: View>: View {
    let title: String
    let symbol: String
    let color: Color
    var value: String?
    @ViewBuilder let page: () -> Page

    init(_ title: String, _ symbol: String, _ color: Color, value: String? = nil, @ViewBuilder page: @escaping () -> Page) {
        self.title = title
        self.symbol = symbol
        self.color = color
        self.value = value
        self.page = page
    }

    var body: some View {
        NavigationLink(destination: page) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(color.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                Text(title).font(.ui(.body))
                Spacer(minLength: 8)
                if let value = value?.nonEmpty {
                    Text(value).font(.ui(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(.vertical, 2)
        }
    }
}

// MARK: - Playback

struct PlaybackSettingsView: View {
    @Environment(PlayerEngine.self) private var player
    @AppStorage("player.skipBack") private var skipBack: Double = 15
    @AppStorage("player.skipForward") private var skipForward: Double = 30
    @AppStorage("player.headphoneChapters") private var headphoneChapters = false
    @AppStorage("player.lockScreenChapter") private var lockScreenChapter = true
    @AppStorage("player.miniSkips") private var miniSkips = false
    @AppStorage(VoiceTap.boostKey) private var voiceBoost = false
    @AppStorage(VoiceTap.silenceKey) private var skipSilence = false
    @AppStorage(AppModel.playNextKey) private var playNext = false
    @AppStorage("player.smartRewind") private var smartRewind = true

    private let intervals: [Double] = [5, 10, 15, 30, 45, 60, 75, 90]

    var body: some View {
        Form {
            Section {
                interval("Skip back", $skipBack)
                interval("Skip forward", $skipForward)
                Picker("Headphone next / previous", selection: $headphoneChapters) {
                    Text("Skip seconds").tag(false)
                    Text("Skip chapter").tag(true)
                }
                Picker("Lock screen bar", selection: $lockScreenChapter) {
                    Text("Chapter").tag(true)
                    Text("Whole book").tag(false)
                }
                Toggle("Skip buttons in narrow player", isOn: $miniSkips)
            } header: {
                Text("Skipping")
            } footer: {
                Text("The narrow player is the small pill shown while you scroll.")
            }
            Section {
                Toggle("Voice boost", isOn: $voiceBoost)
                Toggle("Skip silences", isOn: $skipSilence)
            } header: {
                Text("Sound")
            } footer: {
                Text("Voice boost makes soft narrators louder, for the car or a busy street. Skip silences hurries through long pauses. Both are for audiobooks only.")
            }
            Section("When a Book Ends") {
                Toggle("Play next in series", isOn: $playNext)
            }
            Section {
                Toggle("Smart rewind", isOn: $smartRewind)
            } header: {
                Text("Resuming")
            } footer: {
                Text("Goes back a few seconds when you resume after a pause, more the longer you've been away.")
            }
        }
        .navigationTitle("Playback")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: skipBack) { player.refreshRemoteSkipIntervals() }
        .onChange(of: skipForward) { player.refreshRemoteSkipIntervals() }
        .onChange(of: lockScreenChapter) { player.lockScreenSettingChanged() }
        .onChange(of: voiceBoost) { player.voiceSettingsChanged() }
        .onChange(of: skipSilence) { player.voiceSettingsChanged() }
    }

    private func interval(_ title: String, _ value: Binding<Double>) -> some View {
        Picker(title, selection: value) {
            ForEach(intervals, id: \.self) { Text("\(Int($0)) seconds").tag($0) }
        }
    }
}

struct SleepSettingsView: View {
    @AppStorage("player.shakeExtend") private var shakeExtend = true
    @AppStorage("player.liveActivity") private var liveActivity = true

    var body: some View {
        Form {
            Section {
                Toggle("Shake to extend", isOn: $shakeExtend)
            } footer: {
                Text("Shake your iPhone while the timer runs to start it over. Also works with the screen locked.")
            }
            Section {
                Toggle("Show on Lock Screen", isOn: $liveActivity)
            } footer: {
                Text("Shows the running timer on the Lock Screen and in the Dynamic Island.")
            }
        }
        .navigationTitle("Sleep Timer")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Downloads, library, iCloud

/// Everything saved for offline listening, with the storage it takes.
struct DownloadsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("downloads.cellular") private var cellular = false
    @AppStorage(AppModel.downloadNextKey) private var downloadNext = false
    @AppStorage(AppModel.removeFinishedKey) private var removeFinished = false
    @AppStorage("music.downloadQuality") private var downloadQuality = 0
    @AppStorage(DownloadIndicatorStyle.key) private var indicator = DownloadIndicatorStyle.pill
    @State private var confirmClear = false

    var body: some View {
        let downloads = model.downloads
        let keys = downloads.entries.keys.sorted { downloads.title(for: $0).localizedStandardCompare(downloads.title(for: $1)) == .orderedAscending }
        List {
            if !downloads.active.isEmpty {
                Section {
                    ForEach(downloads.active.keys.sorted(), id: \.self) { key in
                        HStack(spacing: 12) {
                            Text(downloads.title(for: key)).lineLimit(2)
                            Spacer()
                            ProgressView(value: downloads.active[key] ?? 0).frame(width: 80)
                            Button { downloads.cancel(key) } label: { Image(systemName: "xmark.circle") }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Cancel download")
                        }
                    }
                } header: {
                    Text("Downloading")
                } footer: {
                    Text("Goes on when you leave the app.")
                }
            }
            if !downloads.failedKeys.isEmpty {
                Section("Not Finished") {
                    ForEach(downloads.failedKeys, id: \.self) { key in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(downloads.title(for: key)).lineLimit(2)
                            if case .failed(let reason) = downloads.state(for: key) {
                                Text(reason).font(.ui(.caption)).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions { Button("Remove", role: .destructive) { downloads.cancel(key) } }
                    }
                }
            }
            Section {
                Toggle("Download next in series", isOn: $downloadNext)
                Toggle("Remove finished books", isOn: $removeFinished)
                Toggle("Download over cellular", isOn: $cellular)
            } footer: {
                Text("The next book is downloaded when you're most of the way through one. Finished books only leave this device, not your library.")
            }
            musicSection
            Section {
                Picker("Show progress as", selection: $indicator) {
                    Text("Pill at the top").tag(DownloadIndicatorStyle.pill)
                    Text("Ring in the top bar").tag(DownloadIndicatorStyle.ring)
                }
            } footer: {
                Text("Shown while something is downloading. Tap it to see everything that's on its way.")
            }
            Section {
                ForEach(keys, id: \.self) { key in
                    if let entry = downloads.entries[key] {
                        HStack {
                            Text(entry.title).lineLimit(2)
                            Spacer()
                            Text(Self.size(entry.bytes)).font(.ui(.subheadline)).foregroundStyle(.secondary)
                        }
                        .swipeActions { Button("Remove", role: .destructive) { downloads.remove(key) } }
                    }
                }
                if keys.isEmpty { Text("Downloaded books, albums and songs play without a connection.").foregroundStyle(.secondary) }
            } header: {
                Text("On This Device")
            }
            Section {
                LabeledContent("Storage used", value: Self.size(downloads.totalBytes))
                Button("Remove All Downloads", role: .destructive) { confirmClear = true }
                    .disabled(!downloads.hasAnything)
            }
        }
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: cellular) { downloads.cellularSettingChanged() }
        .confirmationDialog("Remove everything you downloaded?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Remove All", role: .destructive) { downloads.removeAll() }
        }
    }

    private var musicSection: some View {
        Section {
            Picker("Download quality", selection: $downloadQuality) {
                Text("Original").tag(0)
                Text("MP3 320 kbps").tag(320)
                Text("MP3 192 kbps").tag(192)
                Text("MP3 128 kbps").tag(128)
                Text("MP3 96 kbps").tag(96)
            }
        } header: {
            Text("Music")
        } footer: {
            Text("Original keeps the file exactly as it is. Lower qualities are converted by your Plex server while downloading, which can be slow on a small NAS; if conversion isn't available the original is downloaded instead. Streaming always plays the original.")
        }
    }

    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

struct LibrarySettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                NavigationLink("Book Metadata") { MetadataSettingsView() }
            } footer: {
                Text("Narrators and chapters read from the files themselves.")
            }
            if let export = model.allBookmarksExport {
                Section {
                    ShareLink(item: export, preview: SharePreview("Epilogue bookmarks")) {
                        Label("Export All Bookmarks and Notes", systemImage: "square.and.arrow.up")
                    }
                } footer: {
                    Text("A text file you can save or send anywhere. A single book's are in the menu on its page.")
                }
            }
            OfflineBrowsingSection()
        }
        .navigationTitle("Library & Metadata")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct OfflineBrowsingSection: View {
    @AppStorage(ImagePipeline.enabledKey) private var saveImages = true
    @State private var imageBytes: Int64 = 0

    var body: some View {
        Section {
            Toggle("Save artwork for offline", isOn: $saveImages)
            LabeledContent("Artwork cache", value: DownloadsView.size(imageBytes))
            Button("Clear Offline Cache") {
                LibraryDiskCache.clear()
                Task {
                    await ImagePipeline.shared.clear()
                    imageBytes = await ImagePipeline.shared.byteCount()
                }
            }
        } header: {
            Text("Offline Browsing")
        } footer: {
            Text("Your library details and artwork are saved on this device, so you can browse everything without a connection. Playing needs a download or a connection.")
        }
        .task { imageBytes = await ImagePipeline.shared.byteCount() }
    }
}

struct CloudSettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(CloudSync.enabledKey) private var iCloudSync = true

    var body: some View {
        Form {
            Section {
                Toggle("Sync with iCloud", isOn: $iCloudSync)
                LabeledContent("Status", value: model.cloud.statusText)
            } footer: {
                Text("Keeps what Epilogue stores itself the same on all your devices: narrators, series, tags, notes, bookmarks, progress, listening history and stats, reading list, goals and font. Plex data syncs through Plex.")
            }
        }
        .navigationTitle("iCloud Sync")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: iCloudSync) { if iCloudSync { model.cloud.syncNow() } }
    }
}

// MARK: - Plex and connection

struct AccountSettingsView: View {
    /// Closes the settings before the app goes somewhere else.
    let close: () -> Void
    var music = false
    @Environment(AppModel.self) private var model
    @Environment(PlayerEngine.self) private var player
    @State private var confirmSignOut = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Account", value: model.user?.displayName ?? "—")
                LabeledContent("Server", value: model.server?.name ?? "—")
                if !music { LabeledContent("Library", value: model.libraryTitle ?? "—") }
            }
            Section {
                if !music {
                    Button("Switch Library") {
                        close()
                        Task { await model.switchLibrary() }
                    }
                }
                Button("Switch Server") {
                    close()
                    Task { await model.switchServer() }
                }
            }
            Section {
                Button("Sign Out", role: .destructive) { confirmSignOut = true }
            }
        }
        .navigationTitle("Plex Account")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Sign out of Plex?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) {
                player.stop()
                close()
                model.signOut()
            }
        }
    }
}
