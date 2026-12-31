# Epilogue: working rules

Native Plex audiobook + music player. Targets: `Epilogue` (iOS), `EpilogueWidgets`, `EpilogueTV` (tvOS), `EpilogueWatch` + `EpilogueWatchWidgets` (Apple Watch remote, embedded in the iOS app, watchOS 10+ because of an original SE). Project is generated from `project.yml` (XcodeGen). No Swift compiler in the dev container; builds run on GitHub macOS runners.

## Feature parity (standing rule, queue model)

Both apps must eventually have the same features, but updates are **iOS-first**:

- A normal update ("run", "testflight", any feature request) builds and changes **iOS only**.
- Whenever a feature, fix or design change is made on iOS and tvOS does not get it in that run, append it to the **tvOS backlog** below (same commit as the iOS change).
- When the user says **"run for ios and tvos"** (or asks for a tvOS update), implement the **entire tvOS backlog plus the new features of that run** on tvOS, empty the backlog, and report what was added.
- The reverse also holds: anything new on tvOS only goes to an **iOS backlog**.
- tvOS adaptations are fine (focus engine, Siri Remote, little keyboard use). Share code via the `includes:` list of `EpilogueTV` in `project.yml` where possible.
- If the user says "exclude <platform>" for a run, that platform is skipped even if it has a backlog.

### Platform-impossible (never backlog)
Apple Watch remote (it belongs to the iPhone), offline downloads and offline library cache on tvOS, home-screen/lock-screen widgets, Live Activities, Siri/App Intents shortcuts, iCloud sync UI, reading along (the transcript needs Apple's on-device Speech API, which tvOS doesn't have, and ebooks are imported through the Files app). Metadata *editing* on tvOS is deferred until the user decides how it should work.

### tvOS backlog (iOS has it, tvOS does not yet)
- "Scroll long titles" setting: song names move along one line instead of wrapping (`LongTitle`).

### iOS backlog (tvOS has it, iOS does not yet)
- "Most Played" songs on the artist page.
- "More by this artist" under an album's songs.
- "Continue Book n" button, numbered covers and each book's status on the series and author pages.

## Fix queue (found by reading the code; fix when asked, remove each one as it's done)
1. A progress report for a book deleted from the server blocks every report behind it for up to 30 days (`PlexReports.run`: `metadata` throws and returns).
2. "Download over cellular" doesn't affect downloads already queued; the pill only says "Waiting".
3. Downloads started on a previous server stay "Waiting" for ever and the pill never goes.
4. The download pill jumps between titles when two downloads run at once.
5. Turning shuffle off moves "Play Next" songs to the end of the queue.
6. Play / Shuffle on an artist page does nothing, without a message, when the song list can't be loaded.
7. A saved (Tailscale) address gets only 2 seconds to answer before the relay wins.
8. Covers are prefetched at full size over mobile data.
9. Starting on the relay asks plex.tv for the server list up to three times.
10. Song rows redraw with every bit of download progress.
11. Albums without a cover show a book icon.
12. Titles are still cut off on Home shelves, album rows and elsewhere (`LongTitle` covers only song lists and the player).
13. Music has no sleep timer button (only Siri sets one).
14. tvOS: "Mark as Finished" can be undone by the player's last report, and fails offline.
15. tvOS: no smart rewind, fixed skip lengths, shuffle and repeat not remembered.
16. tvOS: every playlist's items are fetched again on each playlist load.
17. iOS and tvOS each have their own server connection / address code (and much player logic); share the connection part.

## Tests
`EpilogueTests` (XCTest, runs in the app on the simulator) covers resume position, progress sync, Plex reports, chapter reading and the sound maths. CI runs it after the builds; a failing test stops the build from reaching `main` and TestFlight. Add a test when changing any of those.

## Fonts
Use `.font(.display(.title2, .bold))` for titles and large numbers and `.font(.ui(.subheadline))` for other text, never `.font(.subheadline)` or `design: .serif`, so the font setting reaches every screen (iOS and tvOS).

## Builds and git
- CI builds only when the head commit message has `[run]` (compile check) or `[testflight]` (compile + upload iOS and tvOS to TestFlight), or on manual dispatch.
- Every green build is fast-forwarded to `main` by the workflow's `promote` job. `main` itself never triggers builds.
- Commit messages end with the `Co-Authored-By` and `Claude-Session` trailer lines from the session. Never put `[run]` / `[testflight]` in a commit unless a build is wanted. A merge commit has no token: push an empty `[run]` commit afterwards.
- No PRs unless asked. Bundle ID comes from the `BUNDLE_ID` secret; never hard-code the user's identifiers or email.
