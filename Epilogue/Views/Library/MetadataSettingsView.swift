import SwiftUI

struct MetadataSettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(MetadataIndexer.embeddedKey) private var readEmbedded = true

    var body: some View {
        let indexer = model.indexer
        Form {
            Section {
                Toggle("Read Embedded Metadata", isOn: $readEmbedded)
            } footer: {
                Text("Epilogue can read the narrator (composer tag) and chapters from the M4B and MP3 files. Anything you edit yourself always wins.")
            }

            Section {
                LabeledContent("Book Metadata", value: indexer.fraction.formatted(.percent.precision(.fractionLength(1))))
                if indexer.isRefreshing { ProgressView(value: indexer.fraction) }
            } footer: {
                Text("Track lists, chapters and details are fetched when you open a book, or in the background when you refresh. Once saved they work offline.")
            }

            Section {
                if indexer.isRefreshing {
                    Button("Stop", role: .cancel) { indexer.cancel() }
                } else {
                    Button("Refresh Now") { indexer.refresh(model: model, force: true) }
                        .disabled(!model.isOnline)
                    Button("Fetch Missing Only") { indexer.refresh(model: model, force: false) }
                        .disabled(!model.isOnline)
                }
            } footer: {
                Text("Keep the app open while refreshing. Large libraries on a small server can take a while.")
            }
        }
        .navigationTitle("Metadata")
        .navigationBarTitleDisplayMode(.inline)
        .task { indexer.updateCounts(model: model) }
    }
}
