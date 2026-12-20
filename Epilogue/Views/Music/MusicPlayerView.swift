import SwiftUI

struct MusicMiniPlayer: View {
    let onOpen: () -> Void
    @Environment(MusicEngine.self) private var music
    @Environment(AppModel.self) private var model

    var body: some View {
        if let track = music.current {
            HStack(spacing: 12) {
                CoverView(url: model.imageURL(track.thumb, size: 120), title: "", cornerRadius: 6)
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Button { music.togglePlayPause() } label: {
                    Image(systemName: music.isPlaying ? "pause.fill" : "play.fill")
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 28)
                }
                .buttonStyle(.plain)
                Button { music.next() } label: { Image(systemName: "forward.fill") }
                    .buttonStyle(.plain)
            }
            .font(.title3)
            .padding(.horizontal, 14)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
        }
    }
}

struct MusicPlayerView: View {
    @Environment(MusicEngine.self) private var music
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var scrub: Double?
    @State private var showQueue = false
    @State private var showLyrics = false
    @State private var showSettings = false
    @State private var showPlaylists = false

    var body: some View {
        ZStack {
            ArtworkBackdrop(url: model.imageURL(music.current?.thumb, size: 300), dim: 0.62)
            if let track = music.current {
                content(track)
            }
        }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .onChange(of: music.current == nil) { _, empty in if empty { dismiss() } }
        .sheet(isPresented: $showQueue) { QueueView() }
        .sheet(isPresented: $showLyrics) { LyricsView() }
        .sheet(isPresented: $showSettings) { MusicSettingsView() }
        .sheet(isPresented: $showPlaylists) {
            if let track = music.current { AddToPlaylistSheet(trackIDs: [track.id]) }
        }
    }

    private func content(_ track: MusicTrack) -> some View {
        VStack(spacing: 0) {
            topBar(track)
            Spacer(minLength: 16)
            CoverView(url: model.imageURL(track.thumb, size: 1024), title: track.title, cornerRadius: 8)
                .shadow(color: .black.opacity(0.45), radius: 24, y: 14)
                .scaleEffect(music.isPlaying ? 1 : 0.92)
                .animation(.spring(response: 0.45, dampingFraction: 0.75), value: music.isPlaying)
            Spacer(minLength: 28)
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title).font(.title.weight(.bold)).lineLimit(2).minimumScaleFactor(0.8)
                    Text(track.artist).font(.title3).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Spacer()
                HeartButton(id: track.id, rating: track.rating, plusStyle: true)
                    .font(.system(size: 32))
                    .foregroundStyle(.white)
            }
            scrubber(track).padding(.top, 18)
            transport.padding(.top, 10)
            Spacer(minLength: 24)
            bottomBar
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 8)
    }

    private func topBar(_ track: MusicTrack) -> some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.title2.weight(.semibold)).frame(width: 44, height: 44)
            }
            Spacer()
            Text(track.album.nonEmpty ?? track.artist).font(.headline).lineLimit(1)
            Spacer()
            Menu {
                Button { showPlaylists = true } label: { Label("Add to Playlist…", systemImage: "music.note.list") }
                Button { showSettings = true } label: { Label("Music Settings", systemImage: "slider.horizontal.3") }
                Divider()
                Button(role: .destructive) { music.stop() } label: { Label("Stop Playback", systemImage: "stop.fill") }
            } label: {
                Image(systemName: "ellipsis").font(.title2.weight(.semibold)).frame(width: 44, height: 44)
            }
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
    }

    private func scrubber(_ track: MusicTrack) -> some View {
        let total = max(1, track.duration)
        let live = min(1, max(0, music.position / total))
        let fraction = scrub ?? live
        return VStack(spacing: 8) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(.white).frame(width: max(0, proxy.size.width * fraction))
                }
                .frame(height: scrub == nil ? 4 : 10)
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
            HStack {
                Text(TimeFormat.clock(fraction * total))
                Spacer()
                Text("-" + TimeFormat.clock(total - fraction * total))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.7))
        }
    }

    private var transport: some View {
        HStack {
            Button { music.toggleShuffle() } label: {
                Image(systemName: "shuffle").font(.title3)
                    .foregroundStyle(music.shuffle ? Color.accentColor : .white.opacity(0.7))
            }
            Spacer()
            Button { music.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 34)) }
            Spacer()
            Button { music.togglePlayPause() } label: {
                ZStack {
                    if music.isBuffering {
                        ProgressView().tint(.black).controlSize(.large)
                    } else {
                        Image(systemName: music.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 34))
                            .foregroundStyle(.black)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 84, height: 84)
                .background(Circle().fill(.white))
            }
            Spacer()
            Button { music.next() } label: { Image(systemName: "forward.fill").font(.system(size: 34)) }
            Spacer()
            Button { music.cycleRepeat() } label: {
                Image(systemName: music.repeatMode == .one ? "repeat.1" : "repeat").font(.title3)
                    .foregroundStyle(music.repeatMode == .off ? .white.opacity(0.7) : Color.accentColor)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
    }

    private var bottomBar: some View {
        HStack {
            Button { showLyrics = true } label: { Image(systemName: "quote.bubble") }
            Spacer()
            AirPlayButton().frame(width: 32, height: 32)
            Spacer()
            Button { showQueue = true } label: { Image(systemName: "list.bullet") }
        }
        .buttonStyle(.plain)
        .font(.title2)
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 4)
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
                            Button("Clear") { music.clearUpNext() }.font(.footnote)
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
                        .font(.footnote)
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

    var body: some View {
        NavigationStack {
            Group {
                if let lyrics = music.lyrics {
                    let active = activeIndex(lyrics)
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { offset, line in
                                    Text(line.text.isEmpty ? " " : line.text)
                                        .font(.system(.title3, design: .serif).weight(lyrics.isSynced && offset == active ? .bold : .regular))
                                        .foregroundStyle(!lyrics.isSynced || offset == active ? Color.primary : Color.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .id(offset)
                                        .onTapGesture {
                                            if let time = line.time { music.seek(to: time) }
                                        }
                                }
                            }
                            .padding()
                        }
                        .onChange(of: active) { _, newValue in
                            if let newValue { withAnimation { proxy.scrollTo(newValue, anchor: .center) } }
                        }
                    }
                } else {
                    ContentUnavailableView(
                        "No lyrics",
                        systemImage: "quote.bubble",
                        description: Text("Lyrics show up when the song's file has them embedded.")
                    )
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
