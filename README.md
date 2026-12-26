# Epilogue

A native iOS audiobook player for Plex, built in SwiftUI with iOS 26's Liquid Glass design.
It follows the Prologue-style Plex setup and lets you edit **all** of a book's metadata from the app.

## How Epilogue reads your Plex library

Epilogue uses the common "Prologue" layout:

| Plex (Music library) | Epilogue |
|---|---|
| Album Artist | Author |
| Album | Book |
| Track | File / chapter |
| Collection | Series (or a collection) |

In Plex, open the library's **Edit → Advanced** settings and turn on **Store track progress**,
so listening progress syncs between devices.

## Metadata

Everything can be edited in the app (Book → Edit):

* **Saved to Plex** (and locked so agents don't overwrite them): title, sort title, description,
  publisher, release date, genres, collections, cover art, chapter/file titles, and author name, sort name, bio and photo.
* **Stored in Epilogue** (Plex has no field for these, marked with an iPhone badge): subtitle, displayed author,
  narrators, series name and number, language, tags and personal notes.

## Features in this version

Plex sign-in, automatic home/away connection, library browsing (Listen Now, Library grid/list,
Authors, Series, Collections, Genres, Narrators, Search), chapter-aware player (embedded M4B chapters or
one file per chapter), 0.75–3× speed, sleep timer (minutes or end of chapter, with fade-out), smart rewind,
lock screen / Control Center / AirPods controls, AirPlay, bookmarks with notes, offline downloads,
mark as finished/unplayed, progress sync with Plex, iCloud sync of Epilogue-only data (metadata overlays, bookmarks, progress, stats), Home/Lock Screen widgets, a sleep-timer Live Activity, Siri & Shortcuts ("Resume Epilogue", "Play <book> in Epilogue", pause, sleep timer, bookmark), shake to extend the sleep timer, and listening statistics.

Also: listening that couldn't reach Plex is sent later, downloads go on when the app is closed, an iPad layout with the player always in view, a speed per book, listening goals and a yearly overview, exporting bookmarks and notes, books in the iPhone's search, and an Apple Watch app that is a remote and can keep books on the watch itself. Off by default (Settings): voice boost, skip silences, play or download the next book in a series, remove finished downloads.

### Roadmap

1. Music playback (albums, playlists, queue, gapless)
2. tvOS app
3. Apple Watch app
4. Optional Audiobookshelf back end

## Builds (GitHub Actions, macOS runners)

Nothing builds automatically. A build runs only when:

* a pushed commit message contains **`[run]`**: an unsigned compile check, or
* a pushed commit message contains **`[testflight]`**: compile, archive, and upload to TestFlight, or
* you press **Run workflow** in the Actions tab (once the workflow is on the default branch).

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen).
Every build also regenerates `Epilogue.xcodeproj` and commits it back to the branch, so after a `git pull` you can open it in Xcode directly (no XcodeGen needed). Choose your team and a unique bundle ID under Signing & Capabilities, then run on your iPhone.

### iCloud, widgets and App Groups

The bundle ID is defined once, as `EPILOGUE_BUNDLE_ID` in `project.yml`. The widget extension uses
`<bundle id>.widgets`, the App Group is `group.<bundle id>`, and iCloud key-value storage uses the app's own ID.
With automatic signing, Xcode (or CI, using your App Store Connect key) registers these for you.
In Xcode, pick your team on **both** targets (Epilogue and EpilogueWidgets) under Signing & Capabilities.

### TestFlight setup (one time)

One App Store Connect app holds both the iPhone and the Apple TV build (they share the bundle ID).

1. developer.apple.com → Certificates, IDs & Profiles → Identifiers: note your **Team ID** (Membership details, 10 characters).
2. App Store Connect → Apps → **+ New App**: platforms **iOS** and **tvOS**, any name, the bundle ID you chose (for example `com.yourname.epilogue`; register it under Identifiers first if it isn't in the list), SKU anything.
3. App Store Connect → Users and Access → Integrations → App Store Connect API → generate a key with the **Admin** role. Note the **Key ID** and **Issuer ID**, and download the `.p8` file (only possible once).
4. GitHub → repo → Settings → Secrets and variables → Actions:
   * Secrets (variables with the same names also work): `APPLE_TEAM_ID` (your Team ID), `BUNDLE_ID` (the bundle ID from step 2), `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (paste the full contents of the `.p8` file)
5. Push a commit containing `[testflight]` (or Actions → Run workflow → tick TestFlight). Both apps upload; after a few minutes of processing they appear in App Store Connect → TestFlight.
6. In TestFlight, add yourself as an internal tester (Users and Access first if needed) and install the **TestFlight** app on your iPhone and Apple TV.

Every green build is also fast-forwarded to `main` automatically.

## Offline browsing, download quality and queue sync

- **Offline browsing:** library lists, album/book pages, playlists and artwork are saved on the device the first time they load, so the whole collection can be browsed with no connection. Playing offline needs a download. Manage it in Settings → Offline Browsing.
- **Download quality (music):** Music Settings → Offline. Original, or MP3 at 320/192/128/96 kbps converted by your Plex server while downloading (can be slow on a small NAS; falls back to the original file if conversion isn't available). Audiobooks always download the original.
- **Queue sync:** the music queue (current song, position, shuffle/repeat) syncs through iCloud, so you can pick up on another device. A device that is playing is never interrupted.
