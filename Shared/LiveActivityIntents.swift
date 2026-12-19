import AppIntents

// Buttons on the Live Activity. They run inside the app process (LiveActivityIntent);
// the widget extension only needs the type, so the body is compiled for the app only.

struct TogglePlaybackIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Play or Pause"

    func perform() async throws -> some IntentResult {
        #if EPILOGUE_APP
        await MainActor.run { AppContext.shared.player.togglePlayPause() }
        #endif
        return .result()
    }
}

struct ExtendSleepTimerIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Extend Sleep Timer"

    func perform() async throws -> some IntentResult {
        #if EPILOGUE_APP
        await MainActor.run { AppContext.shared.player.extendSleepTimer() }
        #endif
        return .result()
    }
}
