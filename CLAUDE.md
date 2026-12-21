# Epilogue: working rules

Native Plex audiobook + music player. Targets: `Epilogue` (iOS), `EpilogueWidgets`, `EpilogueTV` (tvOS). Project is generated from `project.yml` (XcodeGen). No Swift compiler in the dev container; builds run on GitHub macOS runners.

## Feature parity (standing rule, queue model)

Both apps must eventually have the same features, but updates are **iOS-first**:

- A normal update ("run", "testflight", any feature request) builds and changes **iOS only**.
- Whenever a feature, fix or design change is made on iOS and tvOS does not get it in that run, append it to the **tvOS backlog** below (same commit as the iOS change).
- When the user says **"run for ios and tvos"** (or asks for a tvOS update), implement the **entire tvOS backlog plus the new features of that run** on tvOS, empty the backlog, and report what was added.
- The reverse also holds: anything new on tvOS only goes to an **iOS backlog**.
- tvOS adaptations are fine (focus engine, Siri Remote, little keyboard use). Share code via the `includes:` list of `EpilogueTV` in `project.yml` where possible.
- If the user says "exclude <platform>" for a run, that platform is skipped even if it has a backlog.

### Platform-impossible (never backlog)
Offline downloads and offline library cache on tvOS, home-screen/lock-screen widgets, Live Activities, Siri/App Intents shortcuts, iCloud sync UI. Metadata *editing* on tvOS is deferred until the user decides how it should work.

### tvOS backlog (iOS has it, tvOS does not yet)
- Continue Listening progress badge: tan glass bead with a bright rim arc for progress (iOS `ProgressRing` in `HomeView.swift`); update `TVRing` to match.
- Book page redesign (stat tiles, inline summary, Chapters/Bookmarks/History/Details tabs with per-book listening sessions (`StatsStore.history`), highlighted current chapter, `Resume • time` button) and lighter chapter reading (`MP4Chapters.compactMoov`, shared already). Apply the layout to `TVBookDetail` together with the Option A album look.
- Music playlists: leave out any playlist containing audiobook-library items, e.g. Plex's automatic "All Music" (iOS `MusicLibrary.isMusic`); tvOS `TVModel.loadPlaylists` only uses a majority rule.
- Bug fixes made on iOS that `TVPlayer`/`TVModel` still need: position overwritten with 0 while a stream is opening (then reported to Plex, which can lose the listener's place); no retry or message when a stream fails; expired sleep timer pausing the next play; `play()` after the end of a book or queue; last-chapter/seek handling as in `PlayerEngine` (`seekPending`); interruption handling (none at all); artwork cleared between songs of one album; `position`/stats written every 0.5 s (batch as in `StatsStore`, separate progress view as in `PlayerScrubber`); `signOut` leaving `tv.bookSections`/`tv.musicSections`, songs, playlists and progress behind; `refresh` results applied after the libraries changed.

### iOS backlog (tvOS has it, iOS does not yet)
None.

## Builds and git
- CI builds only when the head commit message has `[run]` (compile check) or `[testflight]` (compile + upload iOS and tvOS to TestFlight), or on manual dispatch.
- Every green build is fast-forwarded to `main` by the workflow's `promote` job. `main` itself never triggers builds.
- Commit messages end with the `Co-Authored-By` and `Claude-Session` trailer lines from the session. Never put `[run]` / `[testflight]` in a commit unless a build is wanted. A merge commit has no token: push an empty `[run]` commit afterwards.
- No PRs unless asked. Bundle ID comes from the `BUNDLE_ID` secret; never hard-code the user's identifiers or email.
