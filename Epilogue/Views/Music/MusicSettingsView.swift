import SwiftUI

/// The music settings, sorted into short pages like the audiobook ones.
struct MusicSettingsView: View {
    /// True when shown as a tab (no Done button).
    var embedded = false
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    SettingsLink("Listening Stats", "chart.bar.fill", .orange, value: today) { StatsView(startsWithMusic: true) }
                }
                Section {
                    SettingsLink("Playback", "play.fill", .blue) { MusicPlaybackSettingsView() }
                    SettingsLink("Appearance", "textformat", .pink, value: TypefaceSetting.shared.choice.name) { TypefaceSettingsView() }
                }
                Section {
                    SettingsLink("Downloads", "arrow.down", .green, value: model.downloads.summary) { DownloadsView() }
                    SettingsLink("Library", "music.note.house.fill", .brown, value: model.music.sectionTitle) { MusicLibrarySettingsView() }
                    SettingsLink("iCloud Sync", "icloud.fill", .cyan, value: model.cloud.statusText) { CloudSettingsView() }
                    SettingsLink("Last.fm", "dot.radiowaves.left.and.right", .red, value: model.lastfm.isConnected ? model.lastfm.username : "Off") {
                        LastFMSettingsView()
                    }
                }
                Section {
                    SettingsLink("Plex Account", "person.fill", .yellow, value: model.server?.name) {
                        AccountSettingsView(close: { dismiss() }, music: true)
                    }
                    SettingsLink("Connection & Help", "wifi", .gray) { ConnectionSettingsView() }
                }
                Section {
                    Button("Switch to Audiobooks") {
                        dismiss()
                        model.setMode(.audiobooks)
                    }
                } footer: {
                    Text("Epilogue \(PlexIdentity.version)")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 12)
                }
            }
            .navigationTitle("Music Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { if !embedded { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } } }
        }
    }

    private var today: String {
        let seconds = model.stats.today(music: true)
        return seconds < 60 ? "" : "\(TimeFormat.duration(seconds)) today"
    }
}

struct MusicPlaybackSettingsView: View {
    @Environment(MusicEngine.self) private var music
    @AppStorage("music.crossfade") private var crossfade: Double = 0
    @AppStorage("music.leveling") private var leveling = true
    @AppStorage(LRCLIB.settingKey) private var findLyrics = false

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading) {
                    LabeledContent("Crossfade", value: crossfade < 1 ? "Off (gapless)" : "\(Int(crossfade)) s")
                    Slider(value: $crossfade, in: 0...12, step: 1)
                }
            } footer: {
                Text("With crossfade off, songs play gaplessly.")
            }
            Section {
                Toggle("Volume leveling", isOn: $leveling)
                NavigationLink {
                    EqualizerView()
                } label: {
                    LabeledContent("Equalizer", value: EQSettings.shared.enabled ? "On" : "Off")
                }
            } header: {
                Text("Sound")
            } footer: {
                Text("Volume leveling evens out loudness using Plex's loudness analysis, so quiet and loud albums sound alike. Music always streams the original file, with no conversion.")
            }
            Section {
                Toggle("Find missing lyrics online", isOn: $findLyrics)
            } header: {
                Text("Lyrics")
            } footer: {
                Text("For songs without lyrics, Epilogue asks lrclib.net, a free community collection. It's sent the song's title, artist, album and length. What it finds is kept on this device.")
            }
        }
        .navigationTitle("Playback")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: crossfade) { music.settingsChanged() }
        .onChange(of: findLyrics) { music.lyricsSettingChanged() }
    }
}

struct MusicLibrarySettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var changingLibrary = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Music library", value: model.music.sectionTitle ?? "—")
                Button("Change Library") { changingLibrary = true }
            }
            OfflineBrowsingSection()
        }
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $changingLibrary) {
            NavigationStack {
                MusicSetupView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { changingLibrary = false } }
                    }
            }
        }
    }
}

struct LastFMSettingsView: View {
    var body: some View {
        Form { LastFMSection() }
            .navigationTitle("Last.fm")
            .navigationBarTitleDisplayMode(.inline)
    }
}

struct EqualizerView: View {
    @State private var eq = EQSettings.shared

    var body: some View {
        Form {
            Section {
                Toggle("Equalizer", isOn: Binding(get: { eq.enabled }, set: { eq.setEnabled($0) }))
                Menu {
                    ForEach(EQSettings.presets, id: \.name) { preset in
                        Button(preset.name) { eq.apply(preset.gains) }
                    }
                } label: {
                    Label("Presets", systemImage: "slider.vertical.3")
                }
            } footer: {
                Text("This is the setting for all music. Songs and albums can have their own, from the player. Turn it off for the purest sound.")
            }
            Section("Bands") {
                ForEach(0..<10, id: \.self) { band in
                    HStack {
                        Text(label(EQParams.frequencies[band]))
                            .font(.ui(.subheadline).monospacedDigit())
                            .frame(width: 56, alignment: .leading)
                        Slider(
                            value: Binding(get: { Double(eq.general[band]) }, set: { eq.setGain(band, Float($0)) }),
                            in: -12...12, step: 0.5
                        )
                        Text(String(format: "%+.1f", eq.general[band]))
                            .font(.ui(.caption).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            }
        }
        .navigationTitle("Equalizer")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func label(_ frequency: Float) -> String {
        frequency >= 1000 ? "\(Int(frequency / 1000)) kHz" : "\(Int(frequency)) Hz"
    }
}

struct LastFMSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage("lastfm.apiKey") private var apiKey = ""
    @State private var secret = ""
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        let lastfm = model.lastfm
        Section {
            if lastfm.isConnected {
                LabeledContent("Connected as", value: lastfm.username ?? "")
                if !lastfm.pending.isEmpty {
                    LabeledContent("Waiting to send", value: "\(lastfm.pending.count)")
                }
                Button("Disconnect", role: .destructive) { lastfm.disconnect() }
            } else {
                TextField("API key", text: $apiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Shared secret", text: $secret)
                TextField("Username", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
                Button {
                    Task { await connect() }
                } label: {
                    HStack {
                        Text("Connect")
                        if busy { ProgressView() }
                    }
                }
                .disabled(busy || apiKey.isEmpty || secret.isEmpty || username.isEmpty || password.isEmpty)
            }
            if let message { Text(message).font(.ui(.footnote)).foregroundStyle(.red) }
        } header: {
            Text("Last.fm")
        } footer: {
            Text("Scrobbles each song once you've heard half of it. Create a free API account at last.fm/api/account/create to get a key and shared secret. Your password is only sent to Last.fm to sign in and isn't stored.")
        }
    }

    private func connect() async {
        busy = true
        message = nil
        defer { busy = false }
        model.lastfm.saveKeys(apiKey: apiKey, secret: secret)
        do {
            try await model.lastfm.connect(username: username, password: password)
            password = ""
            secret = ""
        } catch {
            message = error.localizedDescription
        }
    }
}
