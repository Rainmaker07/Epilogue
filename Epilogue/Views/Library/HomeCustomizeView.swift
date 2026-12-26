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
