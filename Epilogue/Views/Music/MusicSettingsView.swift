import SwiftUI

struct MusicSettingsView: View {
    /// True when shown as a tab (no Done button).
    var embedded = false
    @Environment(AppModel.self) private var model
    @Environment(MusicEngine.self) private var music
    @Environment(\.dismiss) private var dismiss
    @AppStorage("music.crossfade") private var crossfade: Double = 0
    @AppStorage("music.leveling") private var leveling = true
    @AppStorage("music.downloadQuality") private var downloadQuality = 0
    @AppStorage(PlexStreamLoader.settingKey) private var proxyStreaming = true
    @AppStorage(ImagePipeline.enabledKey) private var saveImages = true
    @State private var changingLibrary = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Library") {
                    LabeledContent("Music library", value: model.music.sectionTitle ?? "—")
                    Button("Change Library") { changingLibrary = true }
                    Button("Switch to Audiobooks") {
                        dismiss()
                        model.setMode(.audiobooks)
                    }
                }

                Section {
                    VStack(alignment: .leading) {
                        LabeledContent("Crossfade", value: crossfade < 1 ? "Off (gapless)" : "\(Int(crossfade)) s")
                        Slider(value: $crossfade, in: 0...12, step: 1)
                    }
                    Toggle("Volume leveling", isOn: $leveling)
                    Toggle("Stream through app connection", isOn: $proxyStreaming)
                    NavigationLink {
                        EqualizerView()
                    } label: {
                        LabeledContent("Equalizer", value: EQSettings.shared.enabled ? "On" : "Off")
                    }
                } header: {
                    Text("Playback")
                } footer: {
                    Text("With crossfade off, songs play gaplessly. Volume leveling evens out loudness using Plex's loudness analysis, so quiet and loud albums sound alike. Music always streams the original file, with no conversion. \"Stream through app connection\" is on by default because it starts reliably; it applies to audiobooks too (restart the song after changing it).")
                }

                Section {
                    Picker("Download quality", selection: $downloadQuality) {
                        Text("Original").tag(0)
                        Text("MP3 320 kbps").tag(320)
                        Text("MP3 192 kbps").tag(192)
                        Text("MP3 128 kbps").tag(128)
                        Text("MP3 96 kbps").tag(96)
                    }
                    Toggle("Save artwork for offline", isOn: $saveImages)
                } header: {
                    Text("Offline")
                } footer: {
                    Text("Original keeps the file exactly as it is. Lower qualities are converted by your Plex server while downloading, which can be slow on a small NAS; if conversion isn't available the original is downloaded instead. Streaming always plays the original.")
                }

                LastFMSection()
            }
            .navigationTitle("Music Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { if !embedded { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } } }
            .onChange(of: crossfade) { music.settingsChanged() }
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
                Text("The equalizer applies to songs that start after you change it. Turn it off for the purest sound.")
            }
            Section("Bands") {
                ForEach(0..<10, id: \.self) { band in
                    HStack {
                        Text(label(EQParams.frequencies[band]))
                            .font(.ui(.subheadline).monospacedDigit())
                            .frame(width: 56, alignment: .leading)
                        Slider(
                            value: Binding(get: { Double(eq.gains[band]) }, set: { eq.setGain(band, Float($0)) }),
                            in: -12...12, step: 0.5
                        )
                        Text(String(format: "%+.1f", eq.gains[band]))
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
