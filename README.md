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

1. In App Store Connect, create an app with your bundle ID (e.g. `com.yourname.epilogue`).
2. In App Store Connect → Users and Access → Integrations, create an API key with the **Admin** role.
3. In GitHub → Settings → Secrets and variables → Actions, add:
   * Variables: `APPLE_TEAM_ID` (10 characters) and `BUNDLE_ID`
   * Secrets: `ASC_KEY_ID`, `ASC_ISSUER_ID`, and `ASC_KEY_P8` (the full contents of the `.p8` file)


## Offline browsing, download quality and queue sync

- **Offline browsing:** library lists, album/book pages, playlists and artwork are saved on the device the first time they load, so the whole collection can be browsed with no connection. Playing offline needs a download. Manage it in Settings → Offline Browsing.
- **Download quality (music):** Music Settings → Offline. Original, or MP3 at 320/192/128/96 kbps converted by your Plex server while downloading (can be slow on a small NAS; falls back to the original file if conversion isn't available). Audiobooks always download the original.
- **Queue sync:** the music queue (current song, position, shuffle/repeat) syncs through iCloud, so you can pick up on another device. A device that is playing is never interrupted.
