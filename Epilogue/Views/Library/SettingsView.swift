import SwiftUI

struct SettingsView: View {
    /// True when shown as a tab (no Done button).
    var embedded = false
    @Environment(AppModel.self) private var model
    @Environment(PlayerEngine.self) private var player
    @Environment(\.dismiss) private var dismiss
    @AppStorage("player.skipBack") private var skipBack: Double = 15
    @AppStorage("player.skipForward") private var skipForward: Double = 30
    @AppStorage("player.smartRewind") private var smartRewind = true
    @AppStorage("player.shakeExtend") private var shakeExtend = true
    @AppStorage("player.miniSkips") private var miniSkips = false
    @AppStorage(PlexStreamLoader.settingKey) private var proxyStreaming = true
    @AppStorage("player.liveActivity") private var liveActivity = true
    @AppStorage(CloudSync.enabledKey) private var iCloudSync = true
    @AppStorage("downloads.cellular") private var downloadOnCellular = false
    @AppStorage(ImagePipeline.enabledKey) private var saveImages = true
    @State private var imageBytes: Int64 = 0
    @State private var testResult: String?
    @State private var testing = false
    @State private var confirmSignOut = false
    @State private var confirmClearDownloads = false

    private let intervals: [Double] = [5, 10, 15, 30, 45, 60, 75, 90]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        StatsView()
                    } label: {
                        Label("Listening Stats", systemImage: "chart.bar.xaxis")
                    }
                }

                Section("Appearance") {
                    NavigationLink { TypefaceSettingsView() } label: {
                        LabeledContent("Font", value: TypefaceSetting.shared.choice.name)
                    }
                }

                Section {
                    NavigationLink("Metadata") { MetadataSettingsView() }
                }

                Section {
                    Button {
                        testing = true
                        Task {
                            testResult = await model.testConnection()
                            testing = false
                        }
                    } label: {
                        HStack {
                            Text("Test Connection")
                            if testing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(testing)
                } footer: {
                    Text("Checks that this device can reach your server and start an audio stream.")
                }

                Section("Plex") {
                    LabeledContent("Account", value: model.user?.displayName ?? "—")
                    LabeledContent("Server", value: model.server?.name ?? "—")
                    LabeledContent("Library", value: model.libraryTitle ?? "—")
                    Button("Switch Library") {
                        dismiss()
                        Task { await model.switchLibrary() }
                    }
                    Button("Switch Server") {
                        dismiss()
                        Task { await model.switchServer() }
                    }
                }

                Section {
                    Picker("Skip back", selection: $skipBack) {
                        ForEach(intervals, id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }
                    Picker("Skip forward", selection: $skipForward) {
                        ForEach(intervals, id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }
                    Toggle("Skip buttons in narrow player", isOn: $miniSkips)
                    Toggle("Smart rewind", isOn: $smartRewind)
                    Toggle("Shake to extend sleep timer", isOn: $shakeExtend)
                    Toggle("Sleep timer Live Activity", isOn: $liveActivity)
                    Toggle("Stream through app connection", isOn: $proxyStreaming)
                } header: {
                    Text("Playback")
                } footer: {
                    Text("\"Skip buttons in narrow player\" keeps them in the small pill shown while scrolling; long titles then scroll. Smart rewind goes back a few seconds when you resume after a pause, longer the longer you've been away. \"Stream through app connection\" is on by default because it starts reliably; turn it off if audio misbehaves (restart the book after changing it).")
                }

                Section {
                    Toggle("Sync with iCloud", isOn: $iCloudSync)
                    LabeledContent("Status", value: model.cloud.statusText)
                } header: {
                    Text("iCloud")
                } footer: {
                    Text("Syncs the data Epilogue stores itself (narrators, series, tags, notes, bookmarks, progress and stats) between your devices. Plex data syncs through Plex.")
                }

                Section {
                    Toggle("Save artwork for offline", isOn: $saveImages)
                    LabeledContent("Artwork cache", value: ByteCountFormatter.string(fromByteCount: imageBytes, countStyle: .file))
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

                Section {
                    NavigationLink {
                        DownloadsList()
                    } label: {
                        LabeledContent("Downloads", value: model.downloads.active.isEmpty
                            ? "\(model.downloads.entries.count) saved"
                            : "Downloading…")
                    }
                    Toggle("Download over cellular", isOn: $downloadOnCellular)
                    LabeledContent("Storage used", value: ByteCountFormatter.string(fromByteCount: model.downloads.totalBytes, countStyle: .file))
                    Button("Remove All Downloads", role: .destructive) { confirmClearDownloads = true }
                        .disabled(model.downloads.entries.isEmpty)
                } header: {
                    Text("Downloads")
                }

                Section {
                    Button("Sign Out", role: .destructive) { confirmSignOut = true }
                } footer: {
                    Text("Epilogue \(PlexIdentity.version)")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !embedded { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
            .onChange(of: iCloudSync) { if iCloudSync { model.cloud.syncNow() } }
            .onChange(of: skipBack) { player.refreshRemoteSkipIntervals() }
            .onChange(of: skipForward) { player.refreshRemoteSkipIntervals() }
            .alert("Connection Test", isPresented: Binding(get: { testResult != nil }, set: { if !$0 { testResult = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(testResult ?? "")
            }
            .confirmationDialog("Sign out of Plex?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign Out", role: .destructive) {
                    player.stop()
                    dismiss()
                    model.signOut()
                }
            }
            .confirmationDialog("Remove all downloaded books?", isPresented: $confirmClearDownloads, titleVisibility: .visible) {
                Button("Remove All", role: .destructive) { model.downloads.removeAll() }
            }
        }
    }
}
