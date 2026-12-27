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
Apple Watch remote (it belongs to the iPhone), offline downloads and offline library cache on tvOS, home-screen/lock-screen widgets, Live Activities, Siri/App Intents shortcuts, iCloud sync UI. Metadata *editing* on tvOS is deferred until the user decides how it should work.

### tvOS backlog (iOS has it, tvOS does not yet)
- Undo a jump: "Back to 3:12:40" after a big skip.
- Speed in 0.05 steps, and a speed per book ("Only for this book").
- Voice boost and skip silences (off by default).
- Play next in series when a book ends (off by default).
- Listening that couldn't reach Plex is kept and sent later, in order (`PlexReports`); saved chapter lists on disk; the next file is preloaded.
- Search field in the Books tab.
- Book page: one line of facts instead of tiles.
- Stats split into audiobooks and music, daily and yearly goals, yearly overview.
- Reading list per server; settings sorted into short pages.
- Connection screen: check it, switch server or library, add a server address by hand (tried again when the current one stops answering).

### iOS backlog (tvOS has it, iOS does not yet)
None.

## Tests
`EpilogueTests` (XCTest, runs in the app on the simulator) covers resume position, progress sync, Plex reports, chapter reading and the sound maths. CI runs it after the builds; a failing test stops the build from reaching `main` and TestFlight. Add a test when changing any of those.

## Fonts
Use `.font(.display(.title2, .bold))` for titles and large numbers and `.font(.ui(.subheadline))` for other text, never `.font(.subheadline)` or `design: .serif`, so the font setting reaches every screen (iOS and tvOS).

## Builds and git
- CI builds only when the head commit message has `[run]` (compile check) or `[testflight]` (compile + upload iOS and tvOS to TestFlight), or on manual dispatch.
- Every green build is fast-forwarded to `main` by the workflow's `promote` job. `main` itself never triggers builds.
- Commit messages end with the `Co-Authored-By` and `Claude-Session` trailer lines from the session. Never put `[run]` / `[testflight]` in a commit unless a build is wanted. A merge commit has no token: push an empty `[run]` commit afterwards.
- No PRs unless asked. Bundle ID comes from the `BUNDLE_ID` secret; never hard-code the user's identifiers or email.
