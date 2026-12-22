import SwiftUI
import UIKit
import WidgetKit

@main
struct EpilogueWatchWidgets: WidgetBundle {
    var body: some Widget { WatchFaceWidget() }
}

struct WatchFaceEntry: TimelineEntry {
    let date: Date
    let book: WatchBook?
}

struct WatchFaceProvider: TimelineProvider {
    private static let sample = WatchBook(id: "0", title: "Your Next Book", author: "Epilogue", fraction: 0.4, remaining: "3h 20m left")

    func placeholder(in context: Context) -> WatchFaceEntry { WatchFaceEntry(date: .now, book: Self.sample) }

    func getSnapshot(in context: Context, completion: @escaping (WatchFaceEntry) -> Void) {
        completion(WatchFaceEntry(date: .now, book: WatchFace.load() ?? Self.sample))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WatchFaceEntry>) -> Void) {
        // The watch app reloads this when the phone reports another book or more progress.
        completion(Timeline(entries: [WatchFaceEntry(date: .now, book: WatchFace.load())], policy: .never))
    }
}

struct WatchFaceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WatchFace", provider: WatchFaceProvider()) { entry in
            WatchFaceView(book: entry.book).containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Continue Listening")
        .description("Your current audiobook and how far you are.")
        .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryCorner, .accessoryInline])
    }
}

struct WatchFaceView: View {
    let book: WatchBook?
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    private let tan = Color(red: 0.85, green: 0.66, blue: 0.47)

    private var fraction: Double { min(1, max(0, book?.fraction ?? 0)) }

    private var details: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(book?.title ?? "Epilogue").font(.headline).lineLimit(1).minimumScaleFactor(0.7).widgetAccentable()
            Text(book?.remaining ?? book?.author ?? "Open the app to pick a book").font(.caption).lineLimit(1)
            Gauge(value: fraction) { EmptyView() }.gaugeStyle(.accessoryLinearCapacity).tint(tan)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        switch family {
        case .accessoryRectangular:
            HStack(spacing: 8) {
                // Tinted watch faces turn pictures into solid blocks, so the cover is for full-colour faces only.
                if renderingMode == .fullColor, let data = WatchFace.cover(for: book), let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit().frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                details
            }
        case .accessoryCorner:
            Image(systemName: "headphones")
                .font(.title3)
                .widgetLabel { Gauge(value: fraction) { Text("Epilogue") }.tint(tan) }
        case .accessoryInline:
            Label(book.map { book in book.remaining.map { "\(book.title), \($0)" } ?? book.title } ?? "Epilogue", systemImage: "headphones")
        default:
            Gauge(value: fraction) {
                Image(systemName: "headphones")
            } currentValueLabel: {
                Image(systemName: "headphones")
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(tan)
        }
    }
}
