import SwiftUI

/// The equalizer over the music player, for this song, its album or all music.
struct TVPlayerEqualizer: View {
    @Environment(TVPlayer.self) private var player

    var body: some View {
        ZStack {
            TVCoverBackground()
            if let item = player.current { TVEqualizerPanel(item: item) }
        }
        .onPlayPauseCommand { player.togglePlayPause() }
    }
}

private struct TVEqualizerPanel: View {
    let item: TVPlayItem
    @Environment(TVPlayer.self) private var player
    @Environment(TVModel.self) private var model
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
            return eq.hasOwn(.song) ? "Only “\(item.title)” uses this." : "A change here is for “\(item.title)” only."
        case .album:
            if eq.hasOwn(.song) { return "This song has its own setting, so you won't hear this here." }
            return eq.hasOwn(.album) ? "This whole album uses this." : "A change here is for this album only."
        case .all:
            if eq.heardScope != .all { return "This \(eq.heardScope == .song ? "song" : "album") has its own setting, so you won't hear this here." }
            return "Used for everything without a setting of its own."
        }
    }

    var body: some View {
        VStack(spacing: 24) {
            HStack(spacing: 18) {
                Text("Equalizer").font(.display(.title2, .bold))
                Button(eq.enabled ? "On" : "Off") { eq.setEnabled(!eq.enabled) }
                    .buttonStyle(TVPillStyle(selected: eq.enabled))
                Spacer()
                ForEach(EQScope.allCases) { option in
                    Button(option.title) { scope = option }
                        .buttonStyle(TVPillStyle(selected: scope == option))
                }
            }
            .focusSection()
            Text(note).font(.ui(.callout)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            chips
                .focusSection()
            HStack(spacing: 20) {
                ForEach(0..<10, id: \.self) { band in column(band) }
            }
            .focusSection()
            footer
                .focusSection()
        }
        .padding(.horizontal, 90)
        .padding(.vertical, 40)
        .task(id: item.id) {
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
            HStack(spacing: 18) {
                if let name = genrePreset, let preset = EQSettings.presets.first(where: { $0.name == name }) {
                    Button("Suggested: \(name)") { choose(preset.gains) }
                        .buttonStyle(TVPillStyle())
                }
                if let heard {
                    Button("From the sound") { choose(heard) }
                        .buttonStyle(TVPillStyle())
                }
                ForEach(EQSettings.presets, id: \.name) { preset in
                    Button(preset.name) { choose(preset.gains) }
                        .buttonStyle(TVPillStyle(selected: eq.enabled && shown == preset.gains))
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    /// One band: more, how much it is, less.
    private func column(_ band: Int) -> some View {
        let frequency = EQParams.frequencies[band]
        let label = frequency >= 1000 ? "\(Int(frequency / 1000))k" : "\(Int(frequency))"
        let gain = shown[band]
        return VStack(spacing: 14) {
            Text(String(format: "%+.0f", gain)).font(.ui(.callout).monospacedDigit())
            Button { change(band, by: 1) } label: { Image(systemName: "plus") }
                .buttonStyle(TVRoundStyle(size: 68))
                .accessibilityLabel("More \(label) hertz")
            ZStack(alignment: .bottom) {
                Capsule().fill(.white.opacity(0.18))
                Capsule().fill(player.cover.accent)
                    .frame(height: max(12, 220 * CGFloat((gain + 12) / 24)))
            }
            .frame(width: 12, height: 220)
            Button { change(band, by: -1) } label: { Image(systemName: "minus") }
                .buttonStyle(TVRoundStyle(size: 68))
                .accessibilityLabel("Less \(label) hertz")
            Text(label).font(.ui(.caption)).foregroundStyle(.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 24) {
            if listening {
                VStack(spacing: 8) {
                    TVBar(fraction: progress)
                    Text(player.isPlaying ? "Listening to the song…" : "Press play, so there's something to hear.")
                        .font(.ui(.caption))
                }
                .frame(width: 600)
            } else {
                Button {
                    heard = nil
                    progress = 0
                    eq.listen()
                    listening = true
                } label: {
                    Label(heard == nil ? "Check from the sound" : "Check again", systemImage: "waveform")
                }
                .buttonStyle(TVPillStyle())
            }
            if scope != .all, eq.hasOwn(scope) {
                Button("Use the general setting") { eq.removeOwn(scope) }
                    .buttonStyle(TVPillStyle())
            }
        }
        .frame(maxWidth: .infinity, minHeight: 90)
    }

    /// Picking or changing switches the equalizer on.
    private func choose(_ gains: [Float]) {
        eq.apply(gains, scope: scope)
        if !eq.enabled { eq.setEnabled(true) }
    }

    private func change(_ band: Int, by step: Float) {
        eq.setGain(band, min(12, max(-12, shown[band] + step)), scope: scope)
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
        guard let server = model.server else { return nil }
        var genres = model.musicAlbums.first { $0.ratingKey == item.albumID }?.genres.map(\.tag) ?? []
        if EQSuggestion.preset(forGenres: genres) == nil, let id = item.albumID,
           let album = try? await server.metadata(id) {
            genres = album.genres.map(\.tag)
            if EQSuggestion.preset(forGenres: genres) == nil, let artistID = album.parentRatingKey,
               let artist = try? await server.metadata(artistID) {
                genres = artist.genres.map(\.tag)
            }
        }
        return EQSuggestion.preset(forGenres: genres)
    }
}
