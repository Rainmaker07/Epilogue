import Foundation

/// Something Plex should know about your listening.
struct PlexReport: Codable, Equatable {
    enum Kind: String, Codable { case progress, finished, unfinished }

    var kind: Kind
    /// The server it belongs to.
    var machine: String
    /// The file (or whole book) it is about.
    var id: String
    /// The book it is part of.
    var book: String
    var state = "stopped"
    var time: TimeInterval = 0
    var duration: TimeInterval = 0
    var date = Date()
    /// Known to be newer than what other devices did, so it isn't checked again halfway through.
    var checked = false

    /// Adds a report. Only the newest position of a book matters; finished files are all kept, in order.
    static func adding(_ report: PlexReport, to list: [PlexReport]) -> [PlexReport] {
        var result = list
        if report.kind == .progress {
            result.removeAll { $0.kind == .progress && $0.machine == report.machine && $0.book == report.book }
        }
        return result + [report]
    }
}

/// Sends reports to Plex one at a time and in order. What can't be delivered (offline, server away) is kept on
/// this device and sent later, so listening to a download on the road reaches Plex too.
@MainActor
final class PlexReports {
    private static let file = "plex-reports.json"
    private var waiting: [PlexReport]
    private var current: PlexReport?
    private var sending: Task<Void, Never>?
    var server: (() -> PlexServer?)?

    init() {
        // After a month it no longer matters, and nothing may hold up the rest forever.
        let limit = Date().addingTimeInterval(-30 * 86_400)
        waiting = (AppFiles.load([PlexReport].self, from: Self.file) ?? []).filter { $0.date > limit }
    }

    func add(_ report: PlexReport) {
        waiting = PlexReport.adding(report, to: waiting)
        save()
        Task { await deliver() }
    }

    /// Whether everything about this book has reached Plex.
    func isDelivered(book: String) -> Bool { current?.book != book && !waiting.contains { $0.book == book } }

    /// Tries to send what is waiting. Safe to call at any time.
    func deliver() async {
        if let sending { return await sending.value }
        guard !waiting.isEmpty, NetworkMonitor.isOnlineNow else { return }
        let task = Task {
            await run()
            sending = nil
        }
        sending = task
        await task.value
    }

    private func run() async {
        while let server = server?(), let index = waiting.firstIndex(where: { $0.machine == server.machineIdentifier }) {
            // An old position must not undo what was listened to on another device since.
            if !waiting[index].checked, Date().timeIntervalSince(waiting[index].date) > 120 {
                let book = waiting[index].book
                let plex: PlexMetadata?
                do {
                    plex = try await server.metadata(book)
                } catch PlexError.http(let code) where code == 400 || code == 404 {
                    // It was deleted from the server: nothing about it can be delivered.
                    waiting.removeAll { $0.book == book && $0.machine == server.machineIdentifier }
                    save()
                    continue
                } catch {
                    return
                }
                guard let plex else {
                    waiting.removeAll { $0.book == book && $0.machine == server.machineIdentifier }
                    save()
                    continue
                }
                let played = TimeInterval(plex.lastViewedAt ?? 0)
                waiting.removeAll { $0.book == book && !$0.checked && $0.kind == .progress && played > $0.date.timeIntervalSince1970 + 5 }
                for position in waiting.indices where waiting[position].book == book { waiting[position].checked = true }
                save()
                continue
            }
            let report = waiting.remove(at: index)
            current = report
            let done = await send(report, to: server)
            current = nil
            if !done {
                // Kept at the front, unless a newer position was added meanwhile.
                let replaced = report.kind == .progress && waiting.contains { $0.kind == .progress && $0.book == report.book }
                if !replaced { waiting.insert(report, at: 0) }
            }
            save()
            if !done { return }
        }
    }

    /// False when it should be tried again later.
    private func send(_ report: PlexReport, to server: PlexServer) async -> Bool {
        do {
            switch report.kind {
            case .finished: try await server.scrobble(report.id)
            case .unfinished: try await server.unscrobble(report.id)
            case .progress:
                // Hours later it shouldn't look like it's playing right now.
                let state = Date().timeIntervalSince(report.date) > 120 ? "stopped" : report.state
                try await server.timeline(ratingKey: report.id, state: state, time: report.time, duration: report.duration)
            }
            return true
        } catch PlexError.http(let code) where code == 400 || code == 404 {
            return true     // it's no longer on the server
        } catch {
            return false
        }
    }

    /// The account was signed out.
    func clear() {
        waiting = []
        save()
    }

    private func save() {
        AppFiles.save((current.map { [$0] } ?? []) + waiting, to: Self.file)
    }
}
