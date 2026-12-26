import Foundation
import Observation

/// Listening goals, and the font: the settings that are the same on all your devices.
@MainActor @Observable
final class SyncedPreferences {
    static let shared = SyncedPreferences()

    struct Values: Codable, Equatable {
        var font: String?
        /// Minutes a day; 0 is off.
        var dailyMinutes = 0
        /// Books a year; 0 is off.
        var yearlyBooks = 0
        var updated = Date.distantPast
    }

    var dailyMinutes: Int { didSet { if dailyMinutes != oldValue { changed() } } }
    var yearlyBooks: Int { didSet { if yearlyBooks != oldValue { changed() } } }
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var updated: Date
    @ObservationIgnored private var merging = false

    private init() {
        let saved = AppFiles.load(Values.self, from: "preferences.json") ?? Values()
        dailyMinutes = saved.dailyMinutes
        yearlyBooks = saved.yearlyBooks
        updated = saved.updated
        TypefaceSetting.shared.onChange = { [weak self] in MainActor.assumeIsolated { self?.changed() } }
    }

    private func changed() {
        guard !merging else { return }
        updated = Date()
        AppFiles.save(export(), to: "preferences.json")
        onChange?()
    }

    func export() -> Values {
        Values(font: TypefaceSetting.shared.choice.rawValue, dailyMinutes: dailyMinutes, yearlyBooks: yearlyBooks, updated: updated)
    }

    func merge(_ data: Data) {
        guard let remote = try? JSONDecoder().decode(Values.self, from: data), remote.updated > updated else { return }
        merging = true
        defer { merging = false }
        updated = remote.updated
        dailyMinutes = remote.dailyMinutes
        yearlyBooks = remote.yearlyBooks
        if let font = remote.font.flatMap(Typeface.init(rawValue:)), font != TypefaceSetting.shared.choice {
            TypefaceSetting.shared.choice = font
        }
        AppFiles.save(export(), to: "preferences.json")
    }
}
