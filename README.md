# SonixLink

A companion app for the HiBy R3 Pro II running **Sonix Player**. SonixLink discovers the player on the local network, browses its library, and provides playback controls from a phone.

## Platforms

- **Android** app: `app/` — requirements, protocol notes, and Android build instructions are below.
- **iOS** app: `ios/` — native SwiftUI project, build instructions, and the unsigned GitHub IPA release workflow are in [`ios/README.md`](ios/README.md). Sideloading (AltStore, SideStore, etc...) only. LiveContainer supported.

## Android features

- **Finds the player automatically.** DNS-SD (`_sonixlink._tcp`) and a UDP beacon on port 7801 provide two independent discovery routes.
- **Browses the library** in six tabs — Tracks, Albums, Artists, Album artists, Playlists, and Favourites.
- **Search** across tracks, albums, and artists.
- **Controls playback**: previous, play/pause, next, five playback modes, favourites, and queue.
- **Now-playing screen** with the player's artwork.
- **Phone volume keys** can change the player volume while the Android app is open.
- **Player-selected accent color** is reflected across the app.

## How it works

The app downloads the player's **own SQLite index** once (`/api/db`) and queries it locally. It also downloads the player's **own thumbnail store** (`/api/covers`) so artwork appears in library rows.

> The thumbnail store contains covers for rows the player has drawn at least once. The more of the library has been browsed on the player, the more artwork the app can show. An album falls back to the first track that has a thumbnail; other rows use an icon.

After syncing, only state and playback commands are sent over the network, plus artwork when needed.

### Protocol

Plain HTTP/1.1 with JSON answers on port **7800**. No binary framing, session, or heartbeat; anything that looks odd opens in a browser and shows itself.

| Request | Answer |
| --- | --- |
| `GET /api/info` | name, model, firmware, track count, scan status, index/thumbnail sizes and timestamps, accent |
| `GET /api/state` | playback state, mode, volume, position, duration, metadata, format, battery, queue position |
| `GET /api/db` | SQLite index file (`503` while the player is scanning) |
| `GET /api/covers` | thumbnail store (`404` before the player has drawn anything) |
| `GET /api/queue` | a window of paths around the playing track |
| `GET /api/favourites` | current favourites |
| `GET /api/art?path=` | one track's full artwork |
| `POST /api/command?do=…` | `play`, `pause`, `toggle`, `next`, `prev`, `seek&value=<seconds>`, `volume&value=<0-100>`, `mode&value=<normal\|repeat_all\|repeat_one\|shuffle\|shuffle_repeat>`, `play_path&path=<path>[&list=<all\|album\|artist\|album_artist\|genre\|favourites\|playlist\|queue>&value=<name>]`, `favourite&path=<path>[&value=0\|1]`, `queue_index&value=<n>`, `scan` |

`play_path` includes the list a track was selected from, so the player's queue becomes that list.

### Discovery

- **mDNS / DNS-SD** — the player announces `_sonixlink._tcp.local` with PTR + SRV + TXT + A records. Android uses `NsdManager`; iOS uses Bonjour service discovery.
- **UDP beacon** — port **7801**, broadcast every two seconds as `SONIXLINK1 <ip> <port> <name>`.

## Requirements

- Android 7.0 (API 24) or newer, or iOS 16 or newer.
- A HiBy R3 Pro II running Sonix Player, with **Wireless → SonixLink** enabled and the phone on the same Wi-Fi network.

## Android crash reports

If the Android app closes unexpectedly, it saves the last trace as `last-crash.txt` in its app data and offers a **Copy** button on the next launch. That trace is more useful than a description like “it closed itself.”

## Android build

Open this folder in Android Studio (Koala or newer). Studio downloads Gradle 8.7 and dependencies on first sync. Run on a phone, or use **Build → Build APK(s)** to create an APK for manual installation.
