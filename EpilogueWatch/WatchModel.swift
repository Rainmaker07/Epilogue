import Foundation
import Observation
import SwiftUI
import UIKit
import WatchConnectivity
import WatchKit
import WidgetKit

/// Everything the watch shows comes from the phone; this keeps the latest of it and passes on what is tapped.
@MainActor @Observable
final class WatchModel: NSObject {
    private(set) var state: WatchState
    private(set) var covers: [String: UIImage] = [:]
    /// The book that was just tapped, until the phone answers.
    private(set) var startingID: String?
    var problem: String?
    /// True once the phone has answered since the app was opened.
    private(set) var isConnected = false
    @ObservationIgnored private var requestedCovers: Set<String> = []
    @ObservationIgnored private var newestCommand = 0
    /// What the phone last said, to go back to when a tap doesn't reach it.
    @ObservationIgnored private var confirmed: WatchState
    /// Tapped before the connection was set up; sent as soon as it is.
    @ObservationIgnored private var waiting: (command: WatchCommand, done: (@MainActor () -> Void)?)?
    @ObservationIgnored private var faceBook: WatchBook?

    override init() {
        var saved = UserDefaults.standard.data(forKey: "state").flatMap { WatchCoder.decode(WatchState.self, $0) } ?? WatchState()
        // A saved state is history: don't let its clock run on.
        saved.now?.isAdvancing = false
        saved.now?.isPlaying = false
        state = saved
        confirmed = saved
        super.init()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    // MARK: Asking the phone

    func refresh() { send(.refresh) }

    func start(_ book: WatchBook) {
        startingID = book.id
        send(.start(bookID: book.id))
    }

    func togglePlayPause() {
        guard let now = state.now else { return }
        send(now.isPlaying ? .pause : .play)
        // Answer the tap at once; the phone's reply corrects it if needed.
        update { now in
            now.position = now.position(at: Date())
            now.asOf = Date()
            now.isPlaying.toggle()
            now.isAdvancing = now.isPlaying
        }
    }

    func setFavourite(_ on: Bool) {
        send(.favourite(on))
        update { $0.isFavourite = on }
    }

    func bookmark(_ done: @escaping @MainActor () -> Void) { send(.bookmark, done: done) }

    private func update(_ change: (inout WatchNow) -> Void) {
        guard var now = state.now else { return }
        change(&now)
        state.now = now
    }

    func send(_ command: WatchCommand, done: (@MainActor () -> Void)? = nil) {
        let session = WCSession.default
        guard session.activationState == .activated else {
            if case .refresh = command { return }       // follows by itself
            waiting = (command, done)
            return
        }
        guard let data = WatchCoder.encode(command) else { return }
        newestCommand += 1
        let number = newestCommand
        session.sendMessageData(data) { [weak self] answer in
            Task { @MainActor in self?.received(answer, number: number, done: done) }
        } errorHandler: { [weak self] _ in
            Task { @MainActor in self?.failed(command, number: number) }
        }
    }

    /// Asks the phone something and waits for its answer. Nil when it can't be reached, or takes too long.
    func ask(_ command: WatchCommand, timeout: TimeInterval = 40) async -> WatchReply? {
        guard WCSession.default.activationState == .activated, let data = WatchCoder.encode(command) else { return nil }
        let (answers, answer) = AsyncStream.makeStream(of: WatchReply?.self)
        WCSession.default.sendMessageData(data) { reply in
            answer.yield(WatchCoder.decode(WatchReply.self, reply))
        } errorHandler: { _ in
            answer.yield(nil)
        }
        let limit = Task {
            try? await Task.sleep(for: .seconds(timeout))
            answer.yield(nil)
        }
        defer { limit.cancel(); answer.finish() }
        for await reply in answers { return reply }
        return nil
    }

    private func received(_ data: Data, number: Int, done: (@MainActor () -> Void)?) {
        isConnected = true
        guard let reply = WatchCoder.decode(WatchReply.self, data) else { return }
        // An older answer must not undo what was tapped after it.
        if number == newestCommand {
            startingID = nil
            if let new = reply.state { apply(new) }
        }
        if let error = reply.error { problem = error } else { done?() }
    }

    private func failed(_ command: WatchCommand, number: Int) {
        guard number == newestCommand else { return }
        startingID = nil
        isConnected = false
        state = confirmed
        if case .refresh = command { return }       // the home screen says so quietly
        problem = "Your iPhone isn't reachable. Keep it nearby with Bluetooth on."
        refresh()
    }

    private func apply(_ new: WatchState) {
        state = new
        confirmed = new
        if let data = WatchCoder.encode(new) { UserDefaults.standard.set(data, forKey: "state") }
        if let book = new.recents.first, book != faceBook { showOnFace(book) }
    }

    private func showOnFace(_ book: WatchBook) {
        faceBook = book
        WatchFace.save(book)
        guard let path = book.cover else { return }
        if let data = try? Data(contentsOf: Self.file(path)) { WatchFace.saveCover(data, path: path) } else { loadCover(path) }
    }

    // MARK: Covers

    private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]

    private static func file(_ path: String) -> URL {
        let name = path.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        return folder.appendingPathComponent("cover\(name).jpg")
    }

    private func shareWithFace(_ data: Data, _ path: String) {
        if path == faceBook?.cover { WatchFace.saveCover(data, path: path) }
    }

    func loadCover(_ path: String?) {
        guard let path, covers[path] == nil, !requestedCovers.contains(path) else { return }
        if let data = try? Data(contentsOf: Self.file(path)), let image = UIImage(data: data) {
            covers[path] = image
            shareWithFace(data, path)
            return
        }
        let session = WCSession.default
        guard session.activationState == .activated, let data = WatchCoder.encode(WatchCommand.cover(path)) else { return }
        requestedCovers.insert(path)
        session.sendMessageData(data) { [weak self] answer in
            Task { @MainActor in
                guard let cover = WatchCoder.decode(WatchReply.self, answer)?.cover, let image = UIImage(data: cover) else {
                    self?.requestedCovers.remove(path)
                    return
                }
                self?.covers[path] = image
                try? cover.write(to: Self.file(path))
                self?.shareWithFace(cover, path)
            }
        } errorHandler: { [weak self] _ in
            Task { @MainActor in self?.requestedCovers.remove(path) }
        }
    }
}

extension WatchModel: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let saved = session.receivedApplicationContext["state"] as? Data
        Task { @MainActor in
            if !self.isConnected, let saved, var last = WatchCoder.decode(WatchState.self, saved) {
                last.now?.isAdvancing = false
                self.apply(last)
            }
            if let next = self.waiting {
                self.waiting = nil
                if WCSession.default.activationState == .activated {
                    self.send(next.command, done: next.done)
                } else {
                    self.startingID = nil
                    self.problem = "Your iPhone isn't reachable. Keep it nearby with Bluetooth on."
                }
            } else {
                self.refresh()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData data: Data) {
        Task { @MainActor in
            guard let new = WatchCoder.decode(WatchState.self, data) else { return }
            self.isConnected = true
            self.apply(new)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let data = context["state"] as? Data else { return }
        Task { @MainActor in
            if let new = WatchCoder.decode(WatchState.self, data) { self.apply(new) }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo info: [String: Any] = [:]) {
        guard let data = info["book"] as? Data else { return }
        Task { @MainActor in
            if let book = WatchCoder.decode(WatchBook.self, data) { self.showOnFace(book) }
        }
    }
}
