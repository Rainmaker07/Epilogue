# Epilogue: working rules

Native Plex audiobook + music player. Targets: `Epilogue` (iOS), `EpilogueWidgets`, `EpilogueTV` (tvOS). Project is generated from `project.yml` (XcodeGen). No Swift compiler in the dev container; builds run on GitHub macOS runners.

## Feature parity (standing rule)

**iOS and tvOS always ship the same features.** Any feature, fix or design change is done for BOTH apps in the same run, unless the user says "exclude <platform>" for that run.

- Share code where possible (add files to the `EpilogueTV` `includes:` list in `project.yml`), otherwise implement the tvOS counterpart in `EpilogueTV/`.
- tvOS adaptations are fine (focus engine, Siri Remote, no keyboard-heavy editing UI), but the capability must exist.
- A feature may be skipped on a platform only if it is impossible there (see "Platform-impossible" below) or the user excluded it for the run. Say so explicitly in the reply.
- At the end of every run, state in one line what changed on each platform, and list any gap left.

### Platform-impossible (not gaps)
Offline downloads and offline library cache storage on tvOS (no persistent storage), home-screen/lock-screen widgets, Live Activities, Siri/App Intents shortcuts, iCloud queue sync UI. Metadata *editing* needs text entry: on tvOS it is deferred until the user decides how it should work.

### Known gaps (tvOS behind iOS), work through these
Search; Series / Authors / Playlists browsing; music artists, songs and playlists tabs; queue screen (Up Next, reorder); lyrics; favourites and star ratings; shuffle / repeat; playback speed; sleep timer; mark finished / unplayed; Reading List; listening stats (pill, tiles); progress rings on covers and "time left"; customizable Home sections; filters, sorting, A-Z index in the book library; music download-free equivalents of EQ / volume leveling / crossfade.

### Known gaps (iOS behind tvOS)
None currently.

## Builds and git
- CI builds only when the head commit message has `[run]` (compile check) or `[testflight]` (compile + upload iOS and tvOS to TestFlight), or on manual dispatch.
- Every green build is fast-forwarded to `main` by the workflow's `promote` job. `main` itself never triggers builds.
- Commit messages end with the `Co-Authored-By` and `Claude-Session` trailer lines from the session. Never put `[run]` / `[testflight]` in a commit unless a build is wanted. A merge commit has no token: push an empty `[run]` commit afterwards.
- No PRs unless asked. Bundle ID comes from the `BUNDLE_ID` secret; never hard-code the user's identifiers or email.
