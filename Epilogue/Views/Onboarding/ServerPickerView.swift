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
                                .font(.ui(.title2))
                                .foregroundStyle(.tint)
                                .frame(width: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(server.name).font(.ui(.headline))
                                Text(server.owned ? "Your server" : "Shared with you")
                                    .font(.ui(.subheadline))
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
    @State private var chosen: Set<String> = []

    var body: some View {
        List {
            Section {
                ForEach(model.sections) { section in
                    Button {
                        if chosen.contains(section.key) { chosen.remove(section.key) } else { chosen.insert(section.key) }
                    } label: {
                        HStack {
                            Label(section.title, systemImage: "books.vertical.fill")
                                .font(.ui(.headline))
                            Spacer()
                            Image(systemName: chosen.contains(section.key) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(chosen.contains(section.key) ? Color.accentColor : .secondary)
                        }
                        .padding(.vertical, 6)
                    }
                    .foregroundStyle(.primary)
                }
            } header: {
                Text(model.server?.name ?? "")
            } footer: {
                Text("Choose one or more music libraries that hold your audiobooks; several are combined into one. Epilogue expects the Prologue-style setup: Album Artist = author, Album = book. Turn on \"Store track progress\" in the library's advanced settings so progress syncs.")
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
            ToolbarItem(placement: .topBarTrailing) {
                Button("Use Selected") {
                    let picked = model.sections.filter { chosen.contains($0.key) }
                    Task { await model.selectLibraries(picked) }
                }
                .disabled(chosen.isEmpty)
            }
        }
        .onAppear { if chosen.isEmpty { chosen = Set(model.libraryIDs) } }
        .refreshable { await model.loadSections() }
    }
}
