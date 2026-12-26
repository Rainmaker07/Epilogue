import AppIntents
import SwiftUI
import WidgetKit

struct ContinueEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct ContinueProvider: TimelineProvider {
    func placeholder(in context: Context) -> ContinueEntry {
        ContinueEntry(date: .now, snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (ContinueEntry) -> Void) {
        completion(ContinueEntry(date: .now, snapshot: SharedStorage.loadSnapshot() ?? .placeholder))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ContinueEntry>) -> Void) {
        let entry = ContinueEntry(date: .now, snapshot: SharedStorage.loadSnapshot() ?? WidgetSnapshot(books: [], updated: .now))
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(30 * 60))))
    }
}

struct ContinueListeningWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ContinueListening", provider: ContinueProvider()) { entry in
            ContinueWidgetView(entry: entry)
        }
        .configurationDisplayName("Continue Listening")
        .description("Jump back into your audiobooks.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular])
    }
}

struct ContinueWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ContinueEntry

    private var books: [WidgetBook] { entry.snapshot.books }

    var body: some View {
        Group {
            switch family {
            case .systemMedium: medium
            case .accessoryRectangular: rectangular
            case .accessoryCircular: circular
            default: small
            }
        }
        .containerBackground(for: .widget) {
            LinearGradient(
                colors: [Color(red: 0.20, green: 0.14, blue: 0.22), Color(red: 0.10, green: 0.08, blue: 0.12)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
    }

    private func link(_ book: WidgetBook) -> URL {
        URL(string: "epilogue://play/\(book.id)") ?? URL(string: "epilogue://open")!
    }

    @ViewBuilder private func cover(_ book: WidgetBook) -> some View {
        if let image = SharedStorage.cover(named: book.cover) {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(1, contentMode: .fill)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.white.opacity(0.14))
                .aspectRatio(1, contentMode: .fit)
                .overlay { Image(systemName: "book.closed.fill").foregroundStyle(.white.opacity(0.6)) }
        }
    }

    /// Plays without opening the app; anywhere else on the book opens it.
    private func playButton(_ book: WidgetBook, size: CGFloat) -> some View {
        Button(intent: PlayWidgetBookIntent(bookID: book.id)) {
            Image(systemName: "play.fill")
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(Color(red: 0.20, green: 0.14, blue: 0.22))
                .frame(width: size, height: size)
                .background(.white, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Play \(book.title)")
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: "headphones").font(.title2)
            Text("Open Epilogue to load your library")
                .font(.caption)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.white.opacity(0.8))
    }

    @ViewBuilder private var small: some View {
        if let book = books.first {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    cover(book).frame(width: 56, height: 56)
                    Spacer()
                    playButton(book, size: 34)
                }
                Spacer(minLength: 0)
                Text(book.title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(2)
                ProgressView(value: book.fraction).tint(.white)
                if let remaining = book.remaining {
                    Text(remaining).font(.caption2).foregroundStyle(.white.opacity(0.7))
                }
            }
            .foregroundStyle(.white)
            .widgetURL(link(book))
        } else {
            empty
        }
    }

    @ViewBuilder private var medium: some View {
        if books.isEmpty {
            empty
        } else {
            HStack(alignment: .top, spacing: 12) {
                ForEach(books.prefix(3)) { book in
                    Link(destination: link(book)) {
                        VStack(alignment: .leading, spacing: 4) {
                            cover(book)
                            Text(book.title).font(.caption.weight(.semibold)).lineLimit(1)
                            ProgressView(value: book.fraction).tint(.white)
                        }
                    }
                    // On top of the link, not inside it, so each has its own tap.
                    .overlay(alignment: .topTrailing) { playButton(book, size: 30).padding(5) }
                }
            }
            .foregroundStyle(.white)
        }
    }

    @ViewBuilder private var rectangular: some View {
        if let book = books.first {
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title).font(.headline).lineLimit(1)
                Text(book.author).font(.caption).lineLimit(1)
                ProgressView(value: book.fraction)
            }
            .widgetURL(link(book))
        } else {
            Text("Epilogue")
        }
    }

    @ViewBuilder private var circular: some View {
        if let book = books.first {
            Gauge(value: book.fraction) {
                Image(systemName: "book.fill")
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .widgetURL(link(book))
        } else {
            Image(systemName: "book.fill")
        }
    }
}
