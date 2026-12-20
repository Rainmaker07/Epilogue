import SwiftUI

/// Turn Home sections on or off and drag them into the order you like.
struct HomeCustomizeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var home = model.home
        NavigationStack {
            List {
                Section {
                    ForEach($home.sections) { $entry in
                        Toggle(entry.id.title, isOn: $entry.enabled)
                    }
                    .onMove { home.sections.move(fromOffsets: $0, toOffset: $1) }
                }
                Section("Stats") {
                    ForEach($home.tiles) { $entry in
                        Toggle(entry.id.title, isOn: $entry.enabled)
                    }
                    .onMove { home.tiles.move(fromOffsets: $0, toOffset: $1) }
                }
                Section {
                    Button("Reset to Default", role: .destructive) { home.reset() }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Home")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                }
            }
            .onChange(of: home.sections) { home.save() }
            .onChange(of: home.tiles) { home.save() }
        }
    }
}

/// Everything saved for offline listening, with storage used.
struct DownloadsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DownloadsList()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct DownloadsList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let downloads = model.downloads
        let keys = downloads.entries.keys.sorted { (downloads.entries[$0]?.title ?? "") < (downloads.entries[$1]?.title ?? "") }
        List {
                if !downloads.active.isEmpty {
                    Section("Downloading") {
                        ForEach(downloads.active.keys.sorted(), id: \.self) { key in
                            HStack {
                                Text(downloads.entries[key]?.title ?? "Downloading…").lineLimit(1)
                                Spacer()
                                ProgressView(value: downloads.active[key] ?? 0).frame(width: 80)
                                Button { downloads.cancel(key) } label: { Image(systemName: "xmark.circle") }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
                Section {
                    ForEach(keys, id: \.self) { key in
                        if let entry = downloads.entries[key] {
                            HStack {
                                Text(entry.title).lineLimit(1)
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: entry.bytes, countStyle: .file))
                                    .foregroundStyle(.secondary)
                            }
                            .swipeActions { Button("Remove", role: .destructive) { downloads.remove(key) } }
                        }
                    }
                } footer: {
                    Text("\(ByteCountFormatter.string(fromByteCount: downloads.totalBytes, countStyle: .file)) used. Swipe to remove.")
                }
            }
            .overlay {
                if keys.isEmpty && downloads.active.isEmpty {
                    ContentUnavailableView("No downloads", systemImage: "tray.and.arrow.down",
                                           description: Text("Downloaded books and albums play without a connection."))
                }
            }
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
    }
}
