import SwiftUI

/// The equalizer over the music player, for this song, its album or all music.
struct EqualizerSheet: View {
    @Environment(MusicEngine.self) private var music
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let track = music.current { EqualizerPanel(track: track) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .coverColored(model.imageURL(music.current?.thumb, size: 300))
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .presentationDetents([.height(600), .large])
        .presentationDragIndicator(.visible)
    }
}

private struct EqualizerPanel: View {
    let track: MusicTrack
    @Environment(MusicEngine.self) private var music
    @Environment(AppModel.self) private var model
    @Environment(\.coverAccent) private var accent
    @State private var eq = EQSettings.shared
    @State private var scope = EQScope.all
    @State private var genrePreset: String?
    @State private var heard: [Float]?
    @State private var listening = false
    @State private var progress = 0.0

    private var shown: [Float] { eq.gains(for: scope) }

    private var note: String {
        switch scope {
        case .song:
            return eq.hasOwn(.song) ? "Only “\(track.title)” uses this." : "A change here is for “\(track.title)” only."
        case .album:
            if eq.hasOwn(.song) { return "This song has its own setting, so you won't hear this here." }
            return eq.hasOwn(.album) ? "All of “\(track.album)” uses this." : "A change here is for “\(track.album)” only."
        case .all:
            if eq.heardScope != .all { return "This \(eq.heardScope == .song ? "song" : "album") has its own setting, so you won't hear this here." }
            return "Used for everything without a setting of its own."
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            Toggle(isOn: Binding(get: { eq.enabled }, set: { eq.setEnabled($0) })) {
                Text("Equalizer").font(.display(.title2, .bold))
            }
            .tint(accent.opacity(0.6))
            Picker("Applies to", selection: $scope) {
                ForEach(EQScope.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(note)
                .font(.ui(.footnote))
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(minHeight: 34)
            chips
            HStack(spacing: 0) {
                ForEach(0..<10, id: \.self) { band in
                    BandSlider(frequency: EQParams.frequencies[band], gain: shown[band], accent: accent) {
                        choose(band: band, $0)
                    }
                }
            }
            .frame(height: 230)
            listenButton
            if scope != .all, eq.hasOwn(scope) {
                Button("Use the general setting") { eq.removeOwn(scope) }
                    .font(.ui(.subheadline, .semibold))
                    .foregroundStyle(accent)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .task(id: track.id) {
            music.useEqualizer(for: track)
            scope = eq.heardScope
            heard = nil
            listening = false
            genrePreset = await findGenrePreset()
        }
        .task(id: listening) { await follow() }
        .onDisappear { EQMeter.shared.stop() }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let name = genrePreset, let preset = EQSettings.presets.first(where: { $0.name == name }) {
                    chip("Suggested: \(name)", gains: preset.gains, suggested: true)
                }
                if let heard { chip("From the sound", gains: heard, suggested: true) }
                ForEach(EQSettings.presets, id: \.name) { preset in
                    chip(preset.name, gains: preset.gains)
                }
            }
        }
    }

    private func chip(_ title: String, gains: [Float], suggested: Bool = false) -> some View {
        let on = eq.enabled && shown == gains && !suggested
        return Button { choose(gains) } label: {
            Text(title)
                .font(.ui(.subheadline, .semibold))
                .foregroundStyle(on ? Color.black.opacity(0.8) : Color.white)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(on ? accent : Color.white.opacity(0.12), in: Capsule())
                .overlay { if suggested { Capsule().strokeBorder(accent, lineWidth: 1.5) } }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var listenButton: some View {
        if listening {
            VStack(spacing: 6) {
                ProgressView(value: progress).tint(accent)
                Text(music.isPlaying ? "Listening to the song…" : "Press play, so there's something to hear.")
                    .font(.ui(.caption))
                    .foregroundStyle(.white.opacity(0.75))
            }
        } else {
            Button {
                heard = nil
                progress = 0
                eq.listen()
                listening = true
            } label: {
                Label(heard == nil ? "Check from the sound" : "Check again", systemImage: "waveform")
                    .font(.ui(.subheadline, .semibold))
            }
            .buttonStyle(.glass)
            Text("Listens for 10 seconds and offers a rough correction.")
                .font(.ui(.caption2))
                .foregroundStyle(.white.opacity(0.6))
        }
    }

    /// Picking or dragging switches the equalizer on.
    private func choose(_ gains: [Float]) {
        eq.apply(gains, scope: scope)
        if !eq.enabled { eq.setEnabled(true) }
    }

    private func choose(band: Int, _ value: Float) {
        eq.setGain(band, value, scope: scope)
        if !eq.enabled { eq.setEnabled(true) }
    }

    private func follow() async {
        guard listening else { return }
        while !Task.isCancelled {
            progress = EQMeter.shared.progress
            if let energy = EQMeter.shared.result {
                heard = EQSuggestion.gains(fromEnergy: energy)
                listening = false
                return
            }
            // Another song started.
            if !EQMeter.shared.isListening {
                listening = false
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    /// From the album's genre, or else the artist's.
    private func findGenrePreset() async -> String? {
        var genres = track.albumID.flatMap { model.music.album($0)?.genres.map(\.tag) } ?? []
        for id in [track.albumID, track.artistID].compactMap({ $0 }) where EQSuggestion.preset(forGenres: genres) == nil {
            guard let found = try? await model.server?.metadata(id) else { continue }
            genres = found.genres.map(\.tag)
        }
        return EQSuggestion.preset(forGenres: genres)
    }
}

/// One upright slider. Drag it, or swipe up and down with VoiceOver.
private struct BandSlider: View {
    let frequency: Float
    let gain: Float
    let accent: Color
    let change: (Float) -> Void

    private var label: String { frequency >= 1000 ? "\(Int(frequency / 1000))k" : "\(Int(frequency))" }

    var body: some View {
        VStack(spacing: 8) {
            Text(gain == 0 ? "0" : String(format: "%+.0f", gain))
                .font(.ui(.caption2).monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
            GeometryReader { geometry in
                let height = geometry.size.height
                let knob = height * CGFloat((12 - gain) / 24)
                ZStack(alignment: .top) {
                    Capsule().fill(.white.opacity(0.16)).frame(width: 5)
                    Capsule().fill(accent)
                        .frame(width: 5, height: abs(knob - height / 2))
                        .offset(y: min(knob, height / 2))
                    Circle().fill(.white)
                        .frame(width: 22, height: 22)
                        .offset(y: knob - 11)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let value = Float(12 - 24 * min(max(drag.location.y / height, 0), 1))
                    let stepped = (value * 2).rounded() / 2
                    if stepped != gain { change(stepped) }
                })
            }
            .padding(.vertical, 11)
            Text(label)
                .font(.ui(.caption2))
                .foregroundStyle(.white.opacity(0.75))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel("\(label) hertz")
        .accessibilityValue(String(format: "%+.1f decibels", gain))
        .accessibilityAdjustableAction { direction in
            change(min(12, max(-12, gain + (direction == .increment ? 1 : -1))))
        }
    }
}
