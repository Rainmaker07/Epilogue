import CoreMotion
import Foundation

/// Detects a shake from the accelerometer. This keeps working with the screen locked
/// because the app is kept alive by background audio.
@MainActor
final class ShakeDetector {
    var onShake: (() -> Void)?

    private let manager = CMMotionManager()
    private var lastShake = Date.distantPast

    func start() {
        guard manager.isAccelerometerAvailable, !manager.isAccelerometerActive else { return }
        manager.accelerometerUpdateInterval = 0.1
        manager.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let a = data?.acceleration else { return }
            let force = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
            MainActor.assumeIsolated { self?.handle(force) }
        }
    }

    func stop() {
        if manager.isAccelerometerActive { manager.stopAccelerometerUpdates() }
    }

    private func handle(_ force: Double) {
        guard force > 2.5, Date().timeIntervalSince(lastShake) > 1.5 else { return }
        lastShake = Date()
        onShake?()
    }
}
