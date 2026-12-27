import Charts
import SwiftUI

/// Listening stats of this Apple TV: audiobooks and music apart, goals, and a look back at the year.
struct TVStatsView: View {
    @Environment(TVModel.self) private var model
    @AppStorage("tv.stats.showsMusic") private var music = false
    @AppStorage("tv.goal.minutes") private var goalMinutes = 0
    @AppStorage("tv.goal.books") private var goalBooks = 0
    @State private var range = 7
    private let stats = TVStats.shared

    private struct Day: Identifiable {
        let id: Date
        let minutes: Double
    }

    var body: some View {
        let days = stats.days(range, music: music)
        let total = days.reduce(0) { $0 + $1.seconds }
        let bars = days.map { Day(id: $0.date, minutes: $0.seconds / 60) }

        ScrollView {
            VStack(spacing: 36) {
                Picker("What", selection: $music) {
                    Text("Audiobooks").tag(false)
                    Text("Music").tag(true)
                }
                .pickerStyle(.segmented)

                if !music { goals }

                HStack(spacing: 30) {
                    TVStatCard(title: "Last \(range) days", value: TimeFormat.duration(total))
                    TVStatCard(title: "Daily average", value: TimeFormat.duration(total / Double(range)))
                    if !music {
                        TVStatCard(title: "Streak", value: stats.streak == 1 ? "1 day" : "\(stats.streak) days")
                        TVStatCard(title: "Books finished", value: "\(model.finishedBooks.count)")
                    }
                }

                VStack(spacing: 20) {
                    Picker("Range", selection: $range) {
                        Text("7 days").tag(7)
                        Text("30 days").tag(30)
                    }
                    .pickerStyle(.segmented)
                    Chart(bars) { day in
                        BarMark(x: .value("Day", day.id, unit: .day), y: .value("Minutes", day.minutes))
                            .foregroundStyle(TVTheme.defaultTint.gradient)
                        if !music, goalMinutes > 0 {
                            RuleMark(y: .value("Goal", goalMinutes))
                                .foregroundStyle(.secondary)
                                .lineStyle(StrokeStyle(lineWidth: 2, dash: [8, 8]))
                        }
                    }
                    .chartYAxisLabel("minutes")
                    .frame(height: 360)
                }

                NavigationLink("Your Year in Listening") { TVYearView() }
            }
            .padding(.horizontal, 90)
            .padding(.vertical, 40)
        }
        .navigationTitle("Listening Stats")
    }

    private var goals: some View {
        let year = Calendar.current.component(.year, from: Date())
        return HStack(spacing: 40) {
            Picker("Daily goal", selection: $goalMinutes) {
                Text("No daily goal").tag(0)
                ForEach([15, 30, 45, 60, 90, 120], id: \.self) { Text("\($0) minutes a day").tag($0) }
            }
            if goalMinutes > 0 {
                ring(Int(stats.today / 60), goalMinutes, "min today")
            }
            Picker("Yearly goal", selection: $goalBooks) {
                Text("No yearly goal").tag(0)
                ForEach([6, 12, 24, 36, 52], id: \.self) { Text("\($0) books a year").tag($0) }
            }
            if goalBooks > 0 {
                ring(model.booksFinished(in: year).count, goalBooks, "books in \(String(year))")
            }
        }
        .pickerStyle(.menu)
    }

    private func ring(_ done: Int, _ goal: Int, _ unit: String) -> some View {
        HStack(spacing: 18) {
            ZStack {
                Circle().stroke(.white.opacity(0.18), lineWidth: 10)
                Circle().trim(from: 0, to: min(1, Double(done) / Double(max(1, goal))))
                    .stroke(TVTheme.cream, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 80, height: 80)
            VStack(alignment: .leading) {
                Text("\(done) / \(goal)").font(.display(.headline, .bold))
                Text(unit).font(.ui(.caption)).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct TVStatCard: View {
    let title: String
    let value: String

    var body: some View {
        VStack(spacing: 8) {
            Text(value).font(.display(.title2, .bold)).lineLimit(1).minimumScaleFactor(0.6)
            Text(title).font(.ui(.callout)).foregroundStyle(.secondary)
        }
        .padding(26)
        .frame(maxWidth: .infinity)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

extension TVModel {
    /// Books finished in a year. Plex keeps when a book was last played, so that day counts.
    func booksFinished(in year: Int) -> [PlexMetadata] {
        finishedBooks.filter { book in
            book.lastViewedAt.map { Calendar.current.component(.year, from: Date(timeIntervalSince1970: TimeInterval($0))) == year } ?? false
        }
    }
}

struct TVYearView: View {
    @Environment(TVModel.self) private var model
    @State private var year = Calendar.current.component(.year, from: Date())
    private let stats = TVStats.shared

    private struct Month: Identifiable {
        let id: Int
        let name: String
        let hours: Double
    }

    var body: some View {
        let months = stats.monthly(year, music: false)
        let total = months.reduce(0, +)
        let musicTotal = stats.monthly(year, music: true).reduce(0, +)
        let finished = model.booksFinished(in: year)
        let names = Calendar.current.shortMonthSymbols
        let bars = months.enumerated().map { Month(id: $0.offset, name: names[$0.offset], hours: $0.element / 3600) }
        let thisYear = Calendar.current.component(.year, from: Date())

        ScrollView {
            VStack(spacing: 36) {
                Picker("Year", selection: $year) {
                    ForEach((thisYear - 2)...thisYear, id: \.self) { Text(String($0)).tag($0) }
                }
                .pickerStyle(.segmented)

                VStack(spacing: 6) {
                    Text(TimeFormat.duration(total)).font(.display(size: 76, .bold))
                    Text("listened to audiobooks in \(String(year))").font(.ui(.callout)).foregroundStyle(.secondary)
                }

                HStack(spacing: 30) {
                    TVStatCard(title: "Books finished", value: "\(finished.count)")
                    TVStatCard(title: "Busiest month", value: busiest(months))
                    TVStatCard(title: "Favourite author", value: favouriteAuthor(finished))
                    TVStatCard(title: "Music", value: TimeFormat.duration(musicTotal))
                }

                Chart(bars) { month in
                    BarMark(x: .value("Month", month.name), y: .value("Hours", month.hours))
                        .foregroundStyle(TVTheme.defaultTint.gradient)
                }
                .chartYAxisLabel("hours")
                .frame(height: 340)

                if !finished.isEmpty {
                    TVSectionTitle("Finished")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 40) { ForEach(finished) { TVCoverButton(item: $0) } }
                            .padding(.vertical, 20)
                    }
                }
            }
            .padding(.horizontal, 90)
            .padding(.vertical, 40)
        }
        .navigationTitle(String(year))
    }

    private func busiest(_ months: [Double]) -> String {
        guard let most = months.max(), most > 0, let index = months.firstIndex(of: most) else { return "–" }
        return Calendar.current.monthSymbols[index]
    }

    private func favouriteAuthor(_ finished: [PlexMetadata]) -> String {
        let counts = Dictionary(grouping: finished, by: \.authorName).mapValues(\.count)
        return counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? "–"
    }
}
