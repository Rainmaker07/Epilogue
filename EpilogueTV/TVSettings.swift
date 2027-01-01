import SwiftUI

/// The settings, sorted into short pages.
struct TVSettingsTab: View {
    @Environment(TVModel.self) private var model
    @Environment(TVPlayer.self) private var player
    @State private var confirmSignOut = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink("Listening Stats") { TVStatsView() }
                }
                Section {
                    NavigationLink("Audiobooks") { TVBookSettings() }
                    NavigationLink("Music") { TVMusicSettings() }
                    NavigationLink("Appearance") { TVAppearanceSettings() }
                }
                Section {
                    NavigationLink { TVConnectionView() } label: {
                        LabeledContent("Server & Connection", value: model.server?.name ?? "—")
                    }
                    Button("Change Libraries") { model.changeLibraries() }
                    Button("Refresh Library") { Task { await model.refresh() } }
                }
                Section {
                    Button("Sign Out", role: .destructive) { confirmSignOut = true }
                } footer: {
                    Text("Epilogue for Apple TV streams from your Plex server. Your progress is shared with the iPhone app through Plex.")
                }
            }
            .navigationTitle("Settings")
            .confirmationDialog("Sign out of Plex?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign Out", role: .destructive) {
                    player.stop()
                    model.signOut()
                }
            } message: {
                Text("You'll need a new code from plex.tv/link to sign in again.")
            }
        }
    }
}

struct TVBookSettings: View {
    @Environment(TVPlayer.self) private var player
    @AppStorage(VoiceTap.boostKey) private var voiceBoost = false
    @AppStorage(VoiceTap.silenceKey) private var skipSilence = false
    @AppStorage(TVPlayer.playNextKey) private var playNext = false
    @AppStorage(TVPlayer.skipBackKey) private var skipBack = 15.0
    @AppStorage(TVPlayer.skipForwardKey) private var skipForward = 30.0
    @AppStorage(TVPlayer.smartRewindKey) private var smartRewind = true

    private func interval(_ title: String, _ value: Binding<Double>) -> some View {
        Picker(title, selection: value) {
            ForEach([5.0, 10, 15, 30, 45, 60, 75, 90], id: \.self) { Text("\(Int($0)) seconds").tag($0) }
        }
    }

    var body: some View {
        List {
            Section {
                Toggle("Voice boost", isOn: $voiceBoost)
                Toggle("Skip silences", isOn: $skipSilence)
            } header: {
                Text("Sound")
            } footer: {
                Text("Voice boost makes soft narrators louder. Skip silences hurries through long pauses.")
            }
            Section("Skipping") {
                interval("Skip back", $skipBack)
                interval("Skip forward", $skipForward)
            }
            Section {
                Toggle("Smart rewind", isOn: $smartRewind)
            } header: {
                Text("Resuming")
            } footer: {
                Text("Goes back a few seconds when you resume after a pause, more the longer you've been away.")
            }
            Section("When a book ends") {
                Toggle("Play next in series", isOn: $playNext)
            }
        }
        .navigationTitle("Audiobooks")
        .onChange(of: skipBack) { player.skipLengthsChanged() }
        .onChange(of: skipForward) { player.skipLengthsChanged() }
        .onChange(of: voiceBoost) { player.voiceSettingsChanged() }
        .onChange(of: skipSilence) { player.voiceSettingsChanged() }
    }
}

struct TVMusicSettings: View {
    @AppStorage("tv.leveling") private var leveling = true
    @AppStorage("tv.crossfade") private var crossfade = 0.0
    @AppStorage(LRCLIB.settingKey) private var findLyrics = false
    @Environment(TVPlayer.self) private var player

    var body: some View {
        List {
            Toggle("Volume leveling", isOn: $leveling)
            Picker("Crossfade", selection: $crossfade) {
                Text("Off").tag(0.0)
                ForEach([3.0, 5.0, 8.0, 12.0], id: \.self) { Text("\(Int($0)) seconds").tag($0) }
            }
            NavigationLink("Equalizer") { TVEqualizerView() }
            Section {
                Toggle("Find missing lyrics online", isOn: $findLyrics)
            } header: {
                Text("Lyrics")
            } footer: {
                Text("Songs without lyrics of their own are looked up on lrclib.net, a free community collection. Their title, artist, album and length are sent there.")
            }
        }
        .navigationTitle("Music")
        .onChange(of: findLyrics) { player.lyricsSettingChanged() }
    }
}

struct TVAppearanceSettings: View {
    var body: some View {
        List {
            NavigationLink { TypefaceSettingsView() } label: {
                LabeledContent("Font", value: TypefaceSetting.shared.choice.name)
            }
            NavigationLink("Home Layout") { TVHomeCustomizeView() }
        }
        .navigationTitle("Appearance")
    }
}

/// How the app reaches Plex: check it, switch server, or add an address by hand.
struct TVConnectionView: View {
    @Environment(TVModel.self) private var model
    @State private var testResult: String?
    @State private var testing = false
    @State private var switching: PlexResource?
    @State private var addresses: [URL] = []
    @State private var typed = ""
    @State private var adding = false
    @State private var problem: String?

    var body: some View {
        List {
            Section {
                LabeledContent("Server", value: model.server?.name ?? "—")
                LabeledContent("Address", value: model.server?.baseURL.absoluteString ?? "—")
                if let server = model.server {
                    LabeledContent("Route", value: PlexRelay.isRelay(server.baseURL) ? "Plex Relay (slow)" : "Direct")
                }
                Button(testing ? "Testing…" : "Test Connection", action: test)
                if let testResult {
                    Text(testResult).font(.ui(.footnote)).foregroundStyle(.secondary)
                }
            } footer: {
                if PlexRelay.isRelay(model.server?.baseURL) {
                    Text("\(PlexRelay.notice) Turn on Remote Access in Plex, or add your server's VPN address below.")
                }
            }
            Section("Servers") {
                ForEach(model.servers) { server in
                    Button {
                        if server.clientIdentifier != model.server?.machineIdentifier { switching = server }
                    } label: {
                        HStack {
                            Text(server.name)
                            Spacer()
                            if server.clientIdentifier == model.server?.machineIdentifier { Image(systemName: "checkmark") }
                        }
                    }
                }
            }
            Section {
                ForEach(addresses, id: \.self) { url in
                    Button { use(url) } label: {
                        HStack {
                            Text(url.absoluteString).lineLimit(1)
                            Spacer()
                            if url == model.server?.baseURL { Image(systemName: "checkmark") }
                        }
                    }
                    .contextMenu {
                        Button("Remove", role: .destructive) {
                            model.removeAddress(url)
                            addresses = model.savedAddresses
                        }
                    }
                }
                TextField("192.168.1.20 or https://…", text: $typed)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                Button(adding ? "Adding…" : "Add Address", action: add)
                    .disabled(adding || typed.trimmingCharacters(in: .whitespaces).isEmpty)
            } header: {
                Text("Your own addresses")
            } footer: {
                Text("Plex's addresses are found by themselves. Add one here for a VPN or your own domain; it's tried again when the current one stops answering. Hold an address to remove it.")
            }
        }
        .navigationTitle("Server & Connection")
        .task {
            addresses = model.savedAddresses
            await model.listServers()
        }
        .confirmationDialog(
            "Switch to \(switching?.name ?? "this server")?",
            isPresented: Binding(get: { switching != nil }, set: { if !$0 { switching = nil } }),
            titleVisibility: .visible, presenting: switching
        ) { server in
            Button("Switch Server") { Task { await model.choose(server) } }
        } message: { _ in
            Text("Playback stops, and you choose its libraries next.")
        }
        .alert("Couldn't connect", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    private func test() {
        guard !testing else { return }
        testing = true
        Task {
            testResult = await model.testConnection()
            testing = false
        }
    }

    private func add() {
        guard let url = PlexServer.address(from: typed) else {
            problem = "That doesn't look like an address. Try something like 192.168.1.20 or https://plex.example.com."
            return
        }
        use(url)
    }

    private func use(_ url: URL) {
        guard !adding else { return }
        adding = true
        Task {
            if let error = await model.useAddress(url) {
                problem = error
            } else {
                typed = ""
                testResult = nil
            }
            addresses = model.savedAddresses
            adding = false
        }
    }
}
