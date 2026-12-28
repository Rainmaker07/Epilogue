import SwiftUI

/// On a book's page: start it and read along, with the ebook or with the transcript.
struct ReadAlongButtons: View {
    let book: Book
    @Environment(PlayerEngine.self) private var player
    @Environment(AppModel.self) private var model
    @AppStorage(ReaderTab.key) private var tab = ReaderTab.book
    @State private var isReading = false

    var body: some View {
        HStack(spacing: 10) {
            button("Read along", symbol: "book", opens: .book)
            button("Transcript", symbol: "text.quote", opens: .transcript)
        }
        .padding(.horizontal, 20)
        .fullScreenCover(isPresented: $isReading, onDismiss: { model.isPlayerOpen = false }) {
            PlayerView(startReading: true)
                .errorAlert(isActive: true)
                .onAppear { model.isPlayerOpen = true }
        }
    }

    private func button(_ name: String, symbol: String, opens: ReaderTab) -> some View {
        Button {
            tab = opens
            Task { await player.start(book, model: model) }
            isReading = true
        } label: {
            Label(name, systemImage: symbol)
                .font(.ui(.subheadline, .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 28)
        }
        .buttonStyle(.glass)
    }
}
