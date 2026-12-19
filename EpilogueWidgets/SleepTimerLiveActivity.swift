import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct SleepTimerLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PlaybackActivityAttributes.self) { context in
            LockScreenActivityView(attributes: context.attributes, state: context.state)
                .padding(16)
                .activityBackgroundTint(Color.black.opacity(0.4))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ActivityCover(name: context.attributes.coverName).frame(width: 46, height: 46)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    SleepCountdown(end: context.state.sleepEnd).font(.title3.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.chapter).font(.subheadline).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ActivityControls(state: context.state)
                }
            } compactLeading: {
                Image(systemName: "moon.zzz.fill")
            } compactTrailing: {
                SleepCountdown(end: context.state.sleepEnd)
                    .font(.caption.monospacedDigit())
                    .frame(maxWidth: 50)
            } minimal: {
                Image(systemName: "moon.zzz.fill")
            }
        }
    }
}

struct SleepCountdown: View {
    let end: Date

    var body: some View {
        Text(timerInterval: Date.now...max(end, Date.now.addingTimeInterval(1)), countsDown: true)
            .multilineTextAlignment(.trailing)
    }
}

struct ActivityCover: View {
    let name: String?

    var body: some View {
        if let image = SharedStorage.cover(named: name) {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(1, contentMode: .fill)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.white.opacity(0.18))
                .overlay { Image(systemName: "book.closed.fill") }
        }
    }
}

struct ActivityControls: View {
    let state: PlaybackActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 12) {
            Button(intent: TogglePlaybackIntent()) {
                Label(state.isPlaying ? "Pause" : "Play", systemImage: state.isPlaying ? "pause.fill" : "play.fill")
                    .frame(maxWidth: .infinity)
            }
            Button(intent: ExtendSleepTimerIntent()) {
                Label("Extend", systemImage: "plus.circle")
                    .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.plain)
        .font(.subheadline.weight(.semibold))
        .padding(.vertical, 8)
        .background(.white.opacity(0.14), in: Capsule())
    }
}

struct LockScreenActivityView: View {
    let attributes: PlaybackActivityAttributes
    let state: PlaybackActivityAttributes.ContentState

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                ActivityCover(name: attributes.coverName).frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(attributes.bookTitle).font(.headline).lineLimit(1)
                    Text(state.chapter).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 0) {
                    Image(systemName: "moon.zzz.fill").font(.caption)
                    SleepCountdown(end: state.sleepEnd).font(.title2.monospacedDigit().weight(.semibold))
                }
            }
            progress
            ActivityControls(state: state)
        }
    }

    @ViewBuilder private var progress: some View {
        if state.isPlaying, let start = state.progressStart, let end = state.progressEnd, end > start {
            ProgressView(timerInterval: start...end, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
        } else {
            ProgressView(value: state.fraction)
        }
    }
}
