import Foundation
import Network
import Observation
import os

/// Tells the app whether any network path is available, so it can browse from its local copy instead of waiting on timeouts.
@MainActor @Observable
final class NetworkMonitor {
    static let shared = NetworkMonitor()

    private(set) var isOnline = true

    nonisolated private static let flag = OSAllocatedUnfairLock(initialState: true)
    /// Readable from any thread or actor.
    nonisolated static var isOnlineNow: Bool { flag.withLock { $0 } }

    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            NetworkMonitor.flag.withLock { $0 = online }
            Task { @MainActor in
                guard let self, self.isOnline != online else { return }
                self.isOnline = online
            }
        }
        monitor.start(queue: DispatchQueue(label: "epilogue.network"))
    }
}
