import Charts
import SwiftUI

struct StatsView: View {
    @Environment(AppModel.self) private var model
    @State private var range = 7

    private struct BookStat: Identifiable {
        let book: Book
        let seconds: TimeInterval
        var id: String { book.id }
    }

    var body: some View {
        let stats = model.stats
        let days = stats.daily(range)
        let rangeTotal = days.reduce(0) { $0 + $1.seconds }

        ScrollView {
            VStack(spacing: 22) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    tile("Last \(range) days", TimeFormat.duration(rangeTotal), "clock")
                    tile("Daily average", TimeFormat.duration(rangeTotal / Double(range)), "chart.line.uptrend.xyaxis")
                    tile("Streak", stats.streak == 1 ? "1 day" : "\(stats.streak) days", "flame")
                    tile("Books finished", "\(model.books.filter { model.isFinished($0) }.count)", "checkmark.circle")
                }

                VStack(alignment: .leading, spacing: 12) {
                    Picker("Range", selection: $range) {
                        Text("7 days").tag(7)
                        Text("30 days").tag(30)
                    }
                    .pickerStyle(.segmented)

                    Chart(days) { day in
                        BarMark(
                            x: .value("Day", day.date, unit: .day),
                            y: .value("Minutes", day.seconds / 60)
                        )
                        .foregroundStyle(Color.accentColor.gradient)
                        .cornerRadius(4)
                    }
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day, count: range == 7 ? 1 : 5)) {
                            AxisValueLabel(format: axisFormat)
                        }
                    }
                    .chartYAxisLabel("minutes")
                    .frame(height: 220)
                }
                .padding(18)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                let top = topBooks
                if !top.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Most Listened")
                            .font(.system(.title3, design: .serif).weight(.bold))
                        ForEach(top) { item in
                            NavigationLink(value: Route.book(item.book.id)) {
                                HStack(spacing: 12) {
                                    CoverView(url: model.imageURL(item.book.thumb, size: 160), title: item.book.title, cornerRadius: 6)
                                        .frame(width: 44, height: 44)
                                    VStack(alignment: .leading) {
                                        Text(item.book.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                        Text(item.book.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    Text(TimeFormat.duration(item.seconds))
                                        .font(.subheadline.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }

                Text("All time: \(TimeFormat.duration(stats.total)). Time is counted in book time, so listening at 2× counts double.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
        }
        .navigationTitle("Listening Stats")
        .navigationBarTitleDisplayMode(.inline)
        .withRoutes()
    }

    private var axisFormat: Date.FormatStyle {
        range == 7 ? .dateTime.weekday(.abbreviated) : .dateTime.day()
    }

    private var topBooks: [BookStat] {
        let totals = model.stats.bookSeconds
        var items: [BookStat] = []
        for book in model.books {
            let seconds = totals[model.key(book.id)] ?? 0
            if seconds > 0 { items.append(BookStat(book: book, seconds: seconds)) }
        }
        items.sort { $0.seconds > $1.seconds }
        return Array(items.prefix(5))
    }

    private func tile(_ title: String, _ value: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).foregroundStyle(.tint)
            Text(value).font(.system(.title2, design: .serif).weight(.bold)).minimumScaleFactor(0.7).lineLimit(1)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}


/// Today's listening time as a small pill; tapping opens the full stats.
struct StatsPill: View {
    @Environment(AppModel.self) private var model
    @State private var showStats = false

    var body: some View {
        let today = model.stats.dayTotals[StatsStore.dayKey(Date())] ?? 0
        Button { showStats = true } label: {
            Label(today < 60 ? "Today" : TimeFormat.duration(today), systemImage: "chart.bar.xaxis")
                .font(.subheadline.weight(.semibold))
        }
        .accessibilityLabel("Listening stats")
        .sheet(isPresented: $showStats) {
            NavigationStack {
                StatsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { showStats = false } }
                    }
            }
        }
    }
}
