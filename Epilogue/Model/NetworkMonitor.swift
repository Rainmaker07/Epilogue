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

    nonisolated private static let costly = OSAllocatedUnfairLock(initialState: false)
    /// Mobile data, a phone's hotspot or Low Data Mode: not the time to fetch things ahead.
    nonisolated static var isExpensiveNow: Bool { costly.withLock { $0 } }

    /// Called when the device moves to another network (Wi-Fi to cellular, home to elsewhere) and is online there.
    @ObservationIgnored var onRouteChange: (() -> Void)?
    @ObservationIgnored private var route: String?
    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            NetworkMonitor.flag.withLock { $0 = online }
            let expensive = path.isExpensive || path.isConstrained
            NetworkMonitor.costly.withLock { $0 = expensive }
            let route = online ? path.availableInterfaces.first?.name ?? "" : "offline"
            Task { @MainActor in
                guard let self else { return }
                if self.isOnline != online { self.isOnline = online }
                let moved = self.route != nil && self.route != route
                self.route = route
                if moved, online { self.onRouteChange?() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "epilogue.network"))
    }
}
