import ActivityKit
import Foundation

/// Shows the sleep timer as a Live Activity (Lock Screen and Dynamic Island).
@MainActor
final class LiveActivityManager {
    private var activity: Activity<PlaybackActivityAttributes>?

    init() {
        // Clean up anything left over from a previous launch.
        Task {
            for old in Activity<PlaybackActivityAttributes>.activities where old.id != activity?.id {
                await old.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    func update(attributes: PlaybackActivityAttributes, state: PlaybackActivityAttributes.ContentState) {
        let content = ActivityContent(state: state, staleDate: state.sleepEnd.addingTimeInterval(30))
        if let activity {
            Task { await activity.update(content) }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        activity = try? Activity.request(attributes: attributes, content: content, pushType: nil)
    }

    func end() {
        guard let current = activity else { return }
        activity = nil
        Task { await current.end(nil, dismissalPolicy: .immediate) }
    }
}
