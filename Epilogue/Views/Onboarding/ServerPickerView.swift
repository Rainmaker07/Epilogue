import SwiftUI

struct ServerPickerView: View {
    @Environment(AppModel.self) private var model
    @State private var connecting: String?

    var body: some View {
        List {
            Section {
                ForEach(model.servers) { server in
                    Button {
                        Task {
                            connecting = server.id
                            _ = await model.connect(to: server)
                            connecting = nil
                        }
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "server.rack")
                                .font(.title2)
                                .foregroundStyle(.tint)
                                .frame(width: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(server.name).font(.headline)
                                Text(server.owned ? "Your server" : "Shared with you")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if connecting == server.id {
                                ProgressView()
                            } else {
                                Circle()
                                    .fill(server.presence ? Color.green : Color.secondary.opacity(0.4))
                                    .frame(width: 8, height: 8)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .foregroundStyle(.primary)
                    .disabled(connecting != nil)
                }
            } footer: {
                Text("Epilogue picks the fastest connection automatically: your home network when you're home, Plex Remote Access when you're away.")
            }
        }
        .overlay {
            if model.isLoadingServers && model.servers.isEmpty {
                ProgressView("Finding servers…")
            } else if model.servers.isEmpty {
                ContentUnavailableView(
                    "No servers found",
                    systemImage: "server.rack",
                    description: Text("Make sure Plex Media Server is running on your NAS and signed in to this account.")
                )
            }
        }
        .navigationTitle("Choose a Server")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Sign Out", role: .destructive) { model.signOut() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await model.loadServers() } } label: { Image(systemName: "arrow.clockwise") }
            }
        }
        .refreshable { await model.loadServers() }
    }
}

struct LibraryPickerView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section {
                ForEach(model.sections) { section in
                    Button {
                        Task { await model.selectLibrary(section) }
                    } label: {
                        Label(section.title, systemImage: "books.vertical.fill")
                            .font(.headline)
                            .padding(.vertical, 6)
                    }
                    .foregroundStyle(.primary)
                }
            } header: {
                Text(model.server?.name ?? "")
            } footer: {
                Text("Choose the music library that holds your audiobooks. Epilogue expects the Prologue-style setup: Album Artist = author, Album = book. Turn on \"Store track progress\" in the library's advanced settings so progress syncs.")
            }
        }
        .overlay {
            if model.sections.isEmpty {
                ContentUnavailableView(
                    "No music libraries",
                    systemImage: "music.note.list",
                    description: Text("Create a Music library in Plex that points at your audiobook folder.")
                )
            }
        }
        .navigationTitle("Choose a Library")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Servers") { Task { await model.switchServer() } }
            }
        }
        .refreshable { await model.loadSections() }
    }
}
