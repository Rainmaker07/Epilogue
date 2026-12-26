import PhotosUI
import SwiftUI

/// Edits every field of a book. Plex-backed fields are written to your server (and locked so
/// Plex agents won't overwrite them); fields Plex has no slot for are stored by Epilogue.
struct MetadataEditorView: View {
    let book: Book
    let tracks: [PlexMetadata]

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: BookDraft
    @State private var trackTitles: [String: String]
    @State private var photoItem: PhotosPickerItem?
    @State private var newCover: UIImage?
    @State private var newCoverData: Data?
    @State private var saving = false
    @State private var errorText: String?

    init(book: Book, tracks: [PlexMetadata]) {
        self.book = book
        self.tracks = tracks
        _draft = State(initialValue: BookDraft(book))
        _trackTitles = State(initialValue: Dictionary(tracks.map { ($0.ratingKey, $0.title) }, uniquingKeysWith: { a, _ in a }))
    }

    var body: some View {
        NavigationStack {
            Form {
                coverSection

                Section("Title") {
                    TextField("Title", text: $draft.title)
                    epilogueField("Subtitle", text: $draft.subtitle)
                    TextField("Sort title", text: $draft.sortTitle)
                }

                Section {
                    epilogueField("Author (shown as)", text: $draft.authorOverride, prompt: book.plexAuthor)
                    HStack(alignment: .top) {
                        TokenEditor(placeholder: "Add narrator", tokens: $draft.narrators)
                        EpilogueBadge()
                    }
                } header: {
                    Text("People")
                } footer: {
                    Text("Plex groups books under the files' Album Artist. To move a book to another author on the server, change that tag; here you can change how the author is shown.")
                }

                Section("Series") {
                    epilogueField("Series name", text: $draft.series)
                    epilogueField("Book number", text: $draft.seriesIndex)
                        .keyboardType(.decimalPad)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Plex collections").font(.ui(.caption)).foregroundStyle(.secondary)
                        TokenEditor(placeholder: "Add collection", tokens: $draft.collections)
                    }
                }

                Section("Publishing") {
                    TextField("Publisher", text: $draft.publisher)
                    Toggle("Release date", isOn: $draft.hasReleaseDate.animation())
                    if draft.hasReleaseDate {
                        DatePicker("Released", selection: $draft.releaseDate, displayedComponents: .date)
                            .environment(\.timeZone, .gmt)      // Plex dates are days in UTC
                    }
                    epilogueField("Language", text: $draft.language)
                }

                Section("Description") {
                    TextEditor(text: $draft.summary)
                        .frame(minHeight: 160)
                }

                Section("Genres") {
                    TokenEditor(placeholder: "Add genre", tokens: $draft.genres)
                }

                Section {
                    TokenEditor(placeholder: "Add tag", tokens: $draft.tags)
                } header: {
                    HStack { Text("Tags"); EpilogueBadge() }
                }

                Section {
                    TextEditor(text: $draft.notes).frame(minHeight: 90)
                } header: {
                    HStack { Text("Personal notes"); EpilogueBadge() }
                }

                if !tracks.isEmpty {
                    Section {
                        NavigationLink {
                            TrackTitlesEditor(tracks: tracks, titles: $trackTitles)
                        } label: {
                            LabeledContent(tracks.count == 1 ? "File title" : "Chapter titles", value: "\(tracks.count)")
                        }
                    } footer: {
                        Text("For multi-file books each file is a chapter, so renaming files renames chapters.")
                    }
                }

                Section {
                } footer: {
                    Label("Marked fields are stored in Epilogue. Everything else is saved to your Plex server and locked against automatic metadata updates.", systemImage: "iphone")
                }
            }
            .navigationTitle("Edit Book")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await save() } }
                            .disabled(draft.title.nonEmpty == nil)
                    }
                }
            }
            .alert("Couldn't save", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorText ?? "")
            }
            .onChange(of: photoItem) { _, item in
                Task { await loadPhoto(item) }
            }
            .interactiveDismissDisabled(saving)
        }
    }

    private var coverSection: some View {
        Section {
            HStack(spacing: 16) {
                Group {
                    if let newCover {
                        Image(uiImage: newCover).resizable().scaledToFill()
                    } else {
                        CoverView(url: model.imageURL(book.thumb, size: 300), title: book.title, cornerRadius: 0)
                    }
                }
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 8) {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label("Choose Cover", systemImage: "photo")
                    }
                    if newCover != nil {
                        Button("Revert", role: .destructive) {
                            newCover = nil
                            newCoverData = nil
                            photoItem = nil
                        }
                        .font(.ui(.subheadline))
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func epilogueField(_ title: String, text: Binding<String>, prompt: String? = nil) -> some View {
        HStack {
            TextField(title, text: text, prompt: Text(prompt ?? title))
            EpilogueBadge()
        }
    }

    private func loadPhoto(_ item: PhotosPickerItem?) async {
        guard let item, let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else { return }
        newCover = image
        newCoverData = image.jpegData(compressionQuality: 0.9)
    }

    private func save() async {
        saving = true
        defer { saving = false }
        // A narrator or tag that was typed but not confirmed yet is added when its field lets go of the keyboard.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        try? await Task.sleep(for: .milliseconds(150))
        do {
            try await model.saveBook(book, draft: draft, coverData: newCoverData, trackTitles: trackTitles, tracks: tracks)
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

struct EpilogueBadge: View {
    var body: some View {
        Image(systemName: "iphone")
            .font(.ui(.caption))
            .foregroundStyle(.tertiary)
            .accessibilityLabel("Stored in Epilogue")
    }
}

struct TrackTitlesEditor: View {
    let tracks: [PlexMetadata]
    @Binding var titles: [String: String]

    var body: some View {
        Form {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                HStack {
                    Text("\(index + 1)")
                        .font(.ui(.subheadline).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 32, alignment: .leading)
                    TextField("Title", text: Binding(
                        get: { titles[track.ratingKey] ?? track.title },
                        set: { titles[track.ratingKey] = $0 }
                    ))
                }
            }
            Section {
                Button("Number All as “Chapter N”") {
                    for (index, track) in tracks.enumerated() { titles[track.ratingKey] = "Chapter \(index + 1)" }
                }
                Button("Restore Original Titles") {
                    for track in tracks { titles[track.ratingKey] = track.title }
                }
            }
        }
        .navigationTitle("Chapter Titles")
    }
}

struct AuthorEditorView: View {
    let author: Author
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var sortName: String
    @State private var summary: String
    @State private var photoItem: PhotosPickerItem?
    @State private var newPhoto: UIImage?
    @State private var saving = false
    @State private var errorText: String?

    init(author: Author) {
        self.author = author
        _name = State(initialValue: author.name)
        _sortName = State(initialValue: author.sortName)
        _summary = State(initialValue: author.summary)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 16) {
                        Group {
                            if let newPhoto {
                                Image(uiImage: newPhoto).resizable().scaledToFill().frame(width: 80, height: 80).clipShape(Circle())
                            } else {
                                AuthorAvatar(url: model.imageURL(author.thumb, size: 200), name: author.name, size: 80)
                            }
                        }
                        PhotosPicker(selection: $photoItem, matching: .images) {
                            Label("Choose Photo", systemImage: "photo")
                        }
                    }
                }
                Section("Name") {
                    TextField("Name", text: $name)
                    TextField("Sort name (e.g. Tolkien, J.R.R.)", text: $sortName)
                }
                Section("Biography") {
                    TextEditor(text: $summary).frame(minHeight: 180)
                }
            }
            .navigationTitle("Edit Author")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else {
                        Button("Save") { Task { await save() } }.disabled(name.nonEmpty == nil)
                    }
                }
            }
            .onChange(of: photoItem) { _, item in
                Task {
                    if let item, let data = try? await item.loadTransferable(type: Data.self) { newPhoto = UIImage(data: data) }
                }
            }
            .alert("Couldn't save", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorText ?? "")
            }
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            try await model.saveAuthor(
                author, name: name, sortName: sortName, summary: summary,
                photoData: newPhoto?.jpegData(compressionQuality: 0.9)
            )
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
