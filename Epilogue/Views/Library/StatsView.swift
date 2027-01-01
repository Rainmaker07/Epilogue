import Charts
import SwiftUI

struct StatsView: View {
    /// Which side to show first, when opened from one of the two. nil: the tab used last.
    var startsWithMusic: Bool?
    @State private var choseStart = false
    @Environment(AppModel.self) private var model
    @AppStorage("stats.music") private var music = false
    @State private var range = 7
    @State private var showGoals = false

    private struct BookStat: Identifiable {
        let book: Book
        let seconds: TimeInterval
        var id: String { book.id }
    }

    var body: some View {
        let stats = model.stats
        let days = stats.daily(range, music: music)
        let rangeTotal = days.reduce(0) { $0 + $1.seconds }

        ScrollView {
            VStack(spacing: 22) {
                Picker("What", selection: $music) {
                    Text("Audiobooks").tag(false)
                    Text("Music").tag(true)
                }
                .pickerStyle(.segmented)

                if !music { GoalsCard { showGoals = true } }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    StatCard(title: "Last \(range) days", value: TimeFormat.duration(rangeTotal), symbol: "clock")
                    StatCard(title: "Daily average", value: TimeFormat.duration(rangeTotal / Double(range)), symbol: "chart.line.uptrend.xyaxis")
                    if music {
                        StatCard(title: "Today", value: TimeFormat.duration(stats.today(music: true)), symbol: "music.note")
                        StatCard(title: "All time", value: TimeFormat.duration(stats.musicTotal), symbol: "infinity")
                    } else {
                        StatCard(title: "Streak", value: stats.streak == 1 ? "1 day" : "\(stats.streak) days", symbol: "flame")
                        StatCard(title: "Books finished", value: "\(model.finishedBooks.count)", symbol: "checkmark.circle")
                    }
                }

                chart(days)

                NavigationLink { YearView() } label: {
                    HStack {
                        Image(systemName: "calendar").foregroundStyle(.tint)
                        Text("Your Year in Listening").font(.ui(.body, .semibold))
                        Spacer()
                        Image(systemName: "chevron.right").font(.ui(.footnote, .semibold)).foregroundStyle(.secondary)
                    }
                    .padding(18)
                    .contentShape(Rectangle())
                    .statsCard()
                }
                .buttonStyle(.plain)

                if !music { mostListened }

                Text(footnote)
                    .font(.ui(.footnote))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Listening Stats")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let startsWithMusic, !choseStart { music = startsWithMusic }
            choseStart = true
        }
        .withRoutes()
        .sheet(isPresented: $showGoals) { GoalsEditor() }
    }

    private var footnote: String {
        if music { return "Music has its own count from this version on; what you listened to before is only in the all-time total." }
        return "All time: \(TimeFormat.duration(model.stats.total)). Time is counted in book time, so listening at 2× counts double. Older days can still include some music."
    }

    private func chart(_ days: [DayStat]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Range", selection: $range) {
                Text("7 days").tag(7)
                Text("30 days").tag(30)
            }
            .pickerStyle(.segmented)

            Chart {
                ForEach(days) { day in
                    BarMark(
                        x: .value("Day", day.date, unit: .day),
                        y: .value("Minutes", day.seconds / 60)
                    )
                    .foregroundStyle(Color.accentColor.gradient)
                    .cornerRadius(4)
                }
                if !music, SyncedPreferences.shared.dailyMinutes > 0 {
                    RuleMark(y: .value("Goal", SyncedPreferences.shared.dailyMinutes))
                        .foregroundStyle(.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }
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
        .statsCard()
    }

    @ViewBuilder private var mostListened: some View {
        let top = topBooks
        if !top.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Most Listened")
                    .font(.display(.title3, .bold))
                ForEach(top) { item in
                    BookStatRow(book: item.book, value: TimeFormat.duration(item.seconds))
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .statsCard()
        }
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
}

// MARK: - Shared pieces

extension View {
    func statsCard() -> some View { glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous)) }
}

struct StatCard: View {
    let title: String
    let value: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).foregroundStyle(.tint)
            Text(value).font(.display(.title2, .bold)).minimumScaleFactor(0.7).lineLimit(1)
            Text(title).font(.ui(.caption)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .statsCard()
        .accessibilityElement(children: .combine)
    }
}

struct BookStatRow: View {
    let book: Book
    let value: String
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationLink(value: Route.book(book.id)) {
            HStack(spacing: 12) {
                CoverView(url: model.imageURL(book.thumb, size: 160), title: book.title, cornerRadius: 6)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading) {
                    Text(book.title).font(.ui(.subheadline, .semibold)).lineLimit(2).multilineTextAlignment(.leading)
                    Text(book.author).font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(value)
                    .font(.ui(.subheadline).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Goals

/// How far along today's and this year's goals are.
struct GoalsCard: View {
    let onEdit: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let goals = SyncedPreferences.shared
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Goals").font(.display(.title3, .bold))
                Spacer()
                Button(goals.dailyMinutes == 0 && goals.yearlyBooks == 0 ? "Set a Goal" : "Edit", action: onEdit)
                    .font(.ui(.subheadline, .semibold))
            }
            if goals.dailyMinutes == 0 && goals.yearlyBooks == 0 {
                Text("Aim for some minutes a day, or a number of books this year.")
                    .font(.ui(.subheadline))
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 18) {
                    if goals.dailyMinutes > 0 {
                        let minutes = Int(model.stats.today() / 60)
                        GoalRing(done: minutes, goal: goals.dailyMinutes, unit: "min today")
                    }
                    if goals.yearlyBooks > 0 {
                        let year = Calendar.current.component(.year, from: Date())
                        GoalRing(done: model.finishedBooks(in: year).count, goal: goals.yearlyBooks, unit: "books in \(String(year))")
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .statsCard()
    }
}

struct GoalRing: View {
    let done: Int
    let goal: Int
    let unit: String

    var body: some View {
        let fraction = min(1, Double(done) / Double(max(1, goal)))
        HStack(spacing: 12) {
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 7)
                Circle().trim(from: 0, to: fraction)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if fraction >= 1 { Image(systemName: "checkmark").font(.ui(.headline)).foregroundStyle(.tint) }
            }
            .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(done) / \(goal)").font(.display(.headline, .bold)).lineLimit(1).minimumScaleFactor(0.7)
                Text(unit).font(.ui(.caption)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(done) of \(goal) \(unit)")
    }
}

struct GoalsEditor: View {
    @State private var goals = SyncedPreferences.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Daily goal", isOn: Binding(get: { goals.dailyMinutes > 0 }, set: { goals.dailyMinutes = $0 ? 30 : 0 }))
                    if goals.dailyMinutes > 0 {
                        Stepper("\(goals.dailyMinutes) minutes a day", value: $goals.dailyMinutes, in: 5...600, step: 5)
                    }
                }
                Section {
                    Toggle("Yearly goal", isOn: Binding(get: { goals.yearlyBooks > 0 }, set: { goals.yearlyBooks = $0 ? 12 : 0 }))
                    if goals.yearlyBooks > 0 {
                        Stepper(goals.yearlyBooks == 1 ? "1 book a year" : "\(goals.yearlyBooks) books a year", value: $goals.yearlyBooks, in: 1...500)
                    }
                }
            }
            .navigationTitle("Goals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - A year

extension AppModel {
    /// Books finished in a year, the latest first. (The day it was first finished on your devices; otherwise the day it was last played.)
    func finishedBooks(in year: Int) -> [Book] {
        finishedBooks.filter { book in
            (progress.record(for: key(book.id))?.finishedOn ?? lastPlayed(book))
                .map { Calendar.current.component(.year, from: $0) == year } ?? false
        }
    }
}

struct YearView: View {
    @Environment(AppModel.self) private var model
    @State private var year = Calendar.current.component(.year, from: Date())

    private struct Month: Identifiable {
        let id: Int
        let name: String
        let hours: Double
    }

    var body: some View {
        let stats = model.stats
        let months = stats.monthly(year)
        let total = months.reduce(0, +)
        let musicTotal = stats.monthly(year, music: true).reduce(0, +)
        let finished = model.finishedBooks(in: year)
        let names = Calendar.current.shortMonthSymbols
        let bars = months.enumerated().map { Month(id: $0.offset, name: names[$0.offset], hours: $0.element / 3600) }

        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 4) {
                    Text(TimeFormat.duration(total)).font(.display(size: 46, .bold))
                    Text("listened to audiobooks in \(String(year))").font(.ui(.subheadline)).foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    StatCard(title: "Books finished", value: "\(finished.count)", symbol: "checkmark.circle")
                    StatCard(title: "Busiest month", value: busiest(months), symbol: "calendar")
                    StatCard(title: "Favourite author", value: favouriteAuthor(finished), symbol: "person")
                    StatCard(title: "Music", value: TimeFormat.duration(musicTotal), symbol: "music.note")
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Month by Month").font(.display(.title3, .bold))
                    Chart(bars) { month in
                        BarMark(x: .value("Month", month.name), y: .value("Hours", month.hours))
                            .foregroundStyle(Color.accentColor.gradient)
                            .cornerRadius(4)
                    }
                    .chartXAxis { AxisMarks { value in AxisValueLabel { Text((value.as(String.self) ?? "").prefix(1)) } } }
                    .chartYAxisLabel("hours")
                    .frame(height: 200)
                }
                .padding(18)
                .statsCard()

                if !finished.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Finished").font(.display(.title3, .bold))
                        ForEach(finished) { book in
                            BookStatRow(book: book, value: model.lastPlayed(book)?.formatted(.dateTime.day().month(.abbreviated)) ?? "")
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .statsCard()
                }
            }
            .padding()
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(String(year))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if years.count > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Year", selection: $year) {
                            ForEach(years, id: \.self) { Text(String($0)).tag($0) }
                        }
                    } label: {
                        Image(systemName: "calendar")
                    }
                    .accessibilityLabel("Choose a year")
                }
            }
        }
    }

    private var years: [Int] {
        Set(model.stats.years + [Calendar.current.component(.year, from: Date())]).sorted(by: >)
    }

    private func busiest(_ months: [TimeInterval]) -> String {
        guard let most = months.max(), most > 0, let index = months.firstIndex(of: most) else { return "–" }
        return Calendar.current.monthSymbols[index]
    }

    private func favouriteAuthor(_ finished: [Book]) -> String {
        let counts = Dictionary(grouping: finished, by: \.author).mapValues(\.count)
        return counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? "–"
    }
}

/// Today's listening time as a small pill; tapping opens the full stats.
struct StatsPill: View {
    @Environment(AppModel.self) private var model
    @State private var showStats = false

    var body: some View {
        // Shown on the music side, where the audiobooks' time isn't what you're after.
        let today = model.stats.today(music: model.mode == .music)
        Button { showStats = true } label: {
            Label(today < 60 ? "Today" : TimeFormat.duration(today), systemImage: "chart.bar.xaxis")
                .font(.ui(.subheadline, .semibold))
        }
        .accessibilityLabel("Listening stats")
        .sheet(isPresented: $showStats) {
            NavigationStack {
                StatsView(startsWithMusic: model.mode == .music)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { showStats = false } }
                    }
            }
        }
    }
}
