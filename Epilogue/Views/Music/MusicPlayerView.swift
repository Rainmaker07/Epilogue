import SwiftUI

struct MusicMiniPlayer: View {
    let onOpen: () -> Void
    @Environment(MusicEngine.self) private var music
    @Environment(AppModel.self) private var model
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @AppStorage("player.miniSkips") private var miniSkips = false

    var body: some View {
        if let track = music.current {
            HStack(spacing: 12) {
                CoverView(url: model.imageURL(track.thumb, size: 120), title: "", cornerRadius: 6)
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 1) {
                    MarqueeText(track.title).font(.display(.callout, .bold))
                    Text(track.artist).font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button { music.togglePlayPause() } label: {
                    Image(systemName: music.isPlaying ? "pause.fill" : "play.fill")
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(music.isPlaying ? "Pause" : "Play")
                if miniSkips || placement != .inline {
                    Button { music.next() } label: { Image(systemName: "forward.fill") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Next song")
                }
            }
            .font(.ui(.title3))
            .padding(.horizontal, 14)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .environment(\.coverSymbol, "music.note")
        }
    }
}

struct MusicPlayerView: View {
    @Environment(MusicEngine.self) private var music
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var showQueue = false
    @State private var showLyrics = false
    @State private var showSettings = false
    @State private var showPlaylists = false
    @State private var showEqualizer = false

    var body: some View {
        ZStack {
            if let track = music.current {
                content(track)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .coverColored(model.imageURL(music.current?.thumb, size: 300))
        .environment(\.colorScheme, .dark)
        .environment(\.coverSymbol, "music.note")
        .foregroundStyle(.white)
        .onChange(of: music.current == nil) { _, empty in if empty { dismiss() } }
        .sheet(isPresented: $showQueue) { QueueView() }
        .sheet(isPresented: $showLyrics) { LyricsView() }
        .sheet(isPresented: $showEqualizer) { EqualizerSheet() }
        .sheet(isPresented: $showSettings) { MusicSettingsView() }
        .sheet(isPresented: $showPlaylists) {
            if let track = music.current { AddToPlaylistSheet(trackIDs: [track.id]) }
        }
    }

    private func content(_ track: MusicTrack) -> some View {
        VStack(spacing: 0) {
            topBar(track)
            Spacer(minLength: 16)
            CoverView(url: model.imageURL(track.thumb, size: 1024), title: track.title, cornerRadius: 16)
                .shadow(color: .black.opacity(0.5), radius: 30, y: 18)
                .scaleEffect(music.isPlaying ? 1 : 0.9)
                .animation(.spring(response: 0.45, dampingFraction: 0.75), value: music.isPlaying)
                .padding(.horizontal, 30)
            Spacer(minLength: 20)
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title).font(.display(.title2, .bold)).lineLimit(2)
                    Text(track.artist).font(.ui(.title3)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Spacer()
                HeartButton(id: track.id, rating: track.rating)
                    .font(.ui(.title2))
                    .foregroundStyle(.white)
            }
            MusicScrubber(track: track).padding(.top, 14)
            transport.padding(.top, 18)
            Spacer(minLength: 18)
            bottomBar
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 8)
    }

    private func topBar(_ track: MusicTrack) -> some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.ui(.headline)).frame(width: 40, height: 40)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Close player")
            Spacer()
            VStack(spacing: 2) {
                Text("PLAYING FROM").font(.ui(.caption2, .semibold)).foregroundStyle(.white.opacity(0.6))
                LongTitle(text: track.album.nonEmpty ?? "Library", alignment: .center).font(.ui(.caption, .semibold))
            }
            // The name gets the room between the buttons; the spacers only what's left.
            .layoutPriority(1)
            Spacer()
            Menu {
                Button { showPlaylists = true } label: { Label("Add to Playlist…", systemImage: "music.note.list") }
                Button { showSettings = true } label: { Label("Music Settings", systemImage: "slider.horizontal.3") }
                Divider()
                Button(role: .destructive) { music.stop() } label: { Label("Stop Playback", systemImage: "stop.fill") }
            } label: {
                Image(systemName: "ellipsis").font(.ui(.headline)).frame(width: 40, height: 40)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .accessibilityLabel("More")
        }
        .padding(.top, 8)
    }

    private var transport: some View {
        HStack {
            Button { music.toggleShuffle() } label: {
                Image(systemName: "shuffle").font(.ui(.title3))
                    .foregroundStyle(.white.opacity(music.shuffle ? 1 : 0.6))
                    .overlay(alignment: .bottom) { onDot(music.shuffle) }
            }
            .accessibilityLabel("Shuffle")
            .accessibilityValue(music.shuffle ? "On" : "Off")
            Spacer()
            Button { music.previous() } label: { Image(systemName: "backward.fill").font(.ui(.title)) }
                .accessibilityLabel("Previous song")
            Spacer()
            Button { music.togglePlayPause() } label: {
                ZStack {
                    if music.isBuffering {
                        ProgressView().tint(.white).controlSize(.large)
                    } else {
                        Image(systemName: music.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 38))
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 86, height: 86)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel(music.isPlaying ? "Pause" : "Play")
            Spacer()
            Button { music.next() } label: { Image(systemName: "forward.fill").font(.ui(.title)) }
                .accessibilityLabel("Next song")
            Spacer()
            Button { music.cycleRepeat() } label: {
                Image(systemName: music.repeatMode == .one ? "repeat.1" : "repeat").font(.ui(.title3))
                    .foregroundStyle(.white.opacity(music.repeatMode == .off ? 0.6 : 1))
                    .overlay(alignment: .bottom) { onDot(music.repeatMode != .off) }
            }
            .accessibilityLabel("Repeat")
            .accessibilityValue(music.repeatMode == .off ? "Off" : music.repeatMode == .one ? "One song" : "All")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
    }

    private func onDot(_ on: Bool) -> some View {
        Circle().fill(.white).frame(width: 5, height: 5).offset(y: 11).opacity(on ? 1 : 0)
    }

    private var bottomBar: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button { showLyrics = true } label: {
                    Image(systemName: "quote.bubble").frame(width: 56, height: 44)
                }
                .accessibilityLabel("Lyrics")
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Capsule())
                Button { showEqualizer = true } label: {
                    Image(systemName: "slider.vertical.3").frame(width: 56, height: 44)
                }
                .accessibilityLabel("Equalizer")
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Capsule())
                sleepMenu
                AirPlayButton()
                    .frame(width: 56, height: 44)
                    .glassEffect(.regular.interactive(), in: Capsule())
                Button { showQueue = true } label: {
                    Image(systemName: "list.bullet").frame(width: 56, height: 44)
                }
                .accessibilityLabel("Queue")
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Capsule())
            }
        }
        .font(.ui(.headline))
    }

    private var sleepMenu: some View {
        Menu {
            if let deadline = music.sleepDeadline {
                Section("Pauses at \(deadline.formatted(date: .omitted, time: .shortened))") {
                    Button("Turn Off", role: .destructive) { music.pause(after: 0) }
                }
            }
            Section("Sleep Timer") {
                ForEach([5, 15, 30, 45, 60], id: \.self) { minutes in
                    Button("\(minutes) minutes") { music.pause(after: minutes) }
                }
            }
        } label: {
            Image(systemName: music.sleepDeadline == nil ? "moon" : "moon.fill").frame(width: 56, height: 44)
                .glassEffect(.regular.interactive(), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sleep timer")
        .accessibilityValue(music.sleepDeadline == nil ? "Off" : "On")
    }
}

/// Its own view, so the half-second position updates don't redraw the whole player.
private struct MusicScrubber: View {
    let track: MusicTrack
    @Environment(MusicEngine.self) private var music
    @Environment(\.coverAccent) private var accent
    @State private var scrub: Double?

    var body: some View {
        let total = max(1, track.duration)
        let live = min(1, max(0, music.position / total))
        let fraction = scrub ?? live
        VStack(spacing: 8) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(accent).frame(width: max(0, proxy.size.width * fraction))
                }
                .frame(height: scrub == nil ? 6 : 12)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { scrub = min(1, max(0, $0.location.x / proxy.size.width)) }
                        .onEnded { value in
                            music.seek(to: min(1, max(0, value.location.x / proxy.size.width)) * total)
                            scrub = nil
                        }
                )
                .animation(.smooth(duration: 0.2), value: scrub == nil)
            }
            .frame(height: 20)
            .accessibilityElement()
            .accessibilityLabel("Position in song")
            .accessibilityValue("\(TimeFormat.clock(fraction * total)) of \(TimeFormat.clock(total))")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: music.seek(to: music.position + 10)
                case .decrement: music.seek(to: music.position - 10)
                @unknown default: break
                }
            }
            HStack {
                Text(TimeFormat.clock(fraction * total))
                Spacer()
                Text("-" + TimeFormat.clock(total - fraction * total))
            }
            .font(.ui(.caption).monospacedDigit())
            .foregroundStyle(.white.opacity(0.7))
        }
    }
}

struct QueueView: View {
    @Environment(MusicEngine.self) private var music
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let current = music.current {
                    Section("Now Playing") {
                        TrackRow(track: current, showArt: true)
                    }
                }
                Section {
                    ForEach(music.upNext) { entry in
                        Button {
                            if let position = music.queue.firstIndex(where: { $0.id == entry.id }) { music.jump(to: position) }
                        } label: {
                            TrackRow(track: entry.track, showArt: true)
                        }
                        .buttonStyle(.plain)
                    }
                    .onMove { music.moveUpNext(from: $0, to: $1) }
                    .onDelete { music.removeUpNext(at: $0) }
                } header: {
                    HStack {
                        Text("Up Next")
                        Spacer()
                        if !music.upNext.isEmpty {
                            Button("Clear") { music.clearUpNext() }.font(.ui(.footnote))
                        }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .listStyle(.plain)
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack {
                        Image(systemName: music.shuffle ? "shuffle" : "arrow.right")
                        if music.repeatMode != .off { Image(systemName: music.repeatMode == .one ? "repeat.1" : "repeat") }
                    }
                    .foregroundStyle(.secondary)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .overlay {
                if music.upNext.isEmpty && music.current != nil {
                    Text("Nothing queued. Use “Play Next” or “Add to Queue” on any song.")
                        .font(.ui(.footnote))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct LyricsView: View {
    @Environment(MusicEngine.self) private var music
    @Environment(\.dismiss) private var dismiss
    @State private var activeLine: Int?

    var body: some View {
        NavigationStack {
            Group {
                if let lyrics = music.lyrics {
                    LyricsLines(lyrics: lyrics, active: activeLine)
                } else {
                    ContentUnavailableView(
                        "No lyrics",
                        systemImage: "quote.bubble",
                        description: Text("Lyrics show up when the song has them. Missing ones can be looked up online: turn it on in Settings › Playback.")
                    )
                }
            }
            .task(id: music.current?.id) {
                while !Task.isCancelled {
                    let line = music.lyrics.flatMap(activeIndex)
                    if line != activeLine { activeLine = line }
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
            .navigationTitle(music.current?.title ?? "Lyrics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func activeIndex(_ lyrics: Lyrics) -> Int? {
        guard lyrics.isSynced else { return nil }
        return lyrics.lines.lastIndex { ($0.time ?? .infinity) <= music.position + 0.2 }
    }
}

/// Draws its lines again only when another one is being sung, not every half second.
private struct LyricsLines: View {
    let lyrics: Lyrics
    let active: Int?
    @Environment(MusicEngine.self) private var music

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { offset, line in
                        let isActive = !lyrics.isSynced || offset == active
                        Text(line.text.isEmpty ? " " : line.text)
                            .font(.display(.title3, lyrics.isSynced && offset == active ? .bold : .regular))
                            .foregroundStyle(isActive ? Color.primary : Color.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(offset)
                            .onTapGesture { if let time = line.time { music.seek(to: time) } }
                    }
                }
                .padding()
            }
            .onChange(of: active) { _, newValue in
                if let newValue { withAnimation { proxy.scrollTo(newValue, anchor: .center) } }
            }
        }
    }
}
