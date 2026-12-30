import SwiftUI

/// Why the connection screen was opened from the switcher.
enum ConnectionSheet: String, Identifiable {
    case check, change
    var id: String { rawValue }
}

/// The connection screen as a sheet, opened by holding the Audiobooks / Music switcher.
struct ConnectionSheetView: View {
    let purpose: ConnectionSheet
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ConnectionSettingsView(testsAtOnce: purpose == .check, close: { dismiss() })
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// How the app reaches Plex: check it, switch server or library, or add an address by hand.
struct ConnectionSettingsView: View {
    var testsAtOnce = false
    /// Closes the screen around this one before the app goes somewhere else.
    var close: (() -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PlexStreamLoader.settingKey) private var proxyStreaming = true
    @State private var testResult: String?
    @State private var testing = false
    @State private var switching: PlexResource?
    @State private var connecting: String?
    @State private var addresses: [URL] = []
    @State private var typed = ""
    @State private var adding = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Server", value: model.server?.name ?? "—")
                LabeledContent("Address", value: model.server?.baseURL.absoluteString ?? "—")
                if let server = model.server {
                    LabeledContent("Route", value: PlexRelay.isRelay(server.baseURL) ? "Plex Relay (slow)" : "Direct")
                }
                Button(action: test) {
                    HStack {
                        Text("Test Connection")
                        if testing { Spacer(); ProgressView() }
                    }
                }
                .disabled(testing)
                if let testResult {
                    Text(testResult).font(.ui(.footnote)).foregroundStyle(.secondary).textSelection(.enabled)
                }
            } footer: {
                if PlexRelay.isRelay(model.server?.baseURL) {
                    Text("\(PlexRelay.notice) Turn on Remote Access in Plex, or add your server's VPN address below.")
                } else {
                    Text("Checks that this device can reach your server and start an audio stream.")
                }
            }

            Section {
                ForEach(model.servers) { server in
                    Button {
                        if server.clientIdentifier != model.server?.machineIdentifier { switching = server }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(server.name)
                                Text(server.owned ? "Your server" : "Shared with you")
                                    .font(.ui(.caption))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if connecting == server.id {
                                ProgressView()
                            } else if server.clientIdentifier == model.server?.machineIdentifier {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                    .disabled(connecting != nil)
                }
                if model.servers.isEmpty {
                    if model.isLoadingServers {
                        ProgressView()
                    } else {
                        Button("Look for Servers") { Task { await loadServers() } }
                    }
                }
                Button("Switch Library") { leave { await model.switchLibrary() } }
            } header: {
                Text("Servers")
            }

            Section {
                ForEach(addresses, id: \.self) { url in
                    Button { use(url) } label: {
                        HStack {
                            Text(url.absoluteString).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if url == model.server?.baseURL { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                    .foregroundStyle(.primary)
                    .swipeActions {
                        Button("Remove", role: .destructive) {
                            model.removeAddress(url)
                            addresses = model.savedAddresses
                        }
                    }
                }
                TextField("192.168.1.20 or https://…", text: $typed)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit(add)
                Button(action: add) {
                    HStack {
                        Text("Add Address")
                        if adding { Spacer(); ProgressView() }
                    }
                }
                .disabled(adding || typed.trimmingCharacters(in: .whitespaces).isEmpty)
            } header: {
                Text("Your Own Addresses")
            } footer: {
                Text("Plex's addresses are found by themselves. Add one here for a VPN or your own domain; it's tried again when the current one stops answering.")
            }

            Section {
                Toggle("Stream through app connection", isOn: $proxyStreaming)
            } footer: {
                Text("On by default because it starts reliably. Turn it off if audio misbehaves, and start the book again after changing it.")
            }
        }
        .navigationTitle("Connection & Help")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            addresses = model.savedAddresses
            if testsAtOnce { test() }
            await loadServers()
        }
        .confirmationDialog(
            "Switch to \(switching?.name ?? "this server")?",
            isPresented: Binding(get: { switching != nil }, set: { if !$0 { switching = nil } }),
            titleVisibility: .visible, presenting: switching
        ) { server in
            Button("Switch Server") { connect(server) }
        } message: { _ in
            Text("Playback stops, and you choose its library next.")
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
            await model.checkConnection()
        }
    }

    /// Errors are shown here: the app's own alert would be hidden behind this sheet.
    private func takeError() {
        if let message = model.errorMessage {
            model.errorMessage = nil
            problem = message
        }
    }

    private func loadServers() async {
        await model.loadServers()
        takeError()
    }

    private func connect(_ server: PlexResource) {
        connecting = server.id
        Task {
            if await model.connect(to: server) { closeScreen() }
            connecting = nil
            takeError()
        }
    }

    private func leave(_ go: @escaping () async -> Void) {
        closeScreen()
        Task { await go() }
    }

    private func closeScreen() {
        if let close { close() } else { dismiss() }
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
