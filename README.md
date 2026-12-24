<div align="center">

<img src=".github/assets/icon.png" alt="BitChord app icon" width="112" height="112">

# BitChord iOS (iPhone & iPad)

**Native iOS client for [BitChord](https://github.com/kushagrasinghx/BitChord) (iPhone &amp; iPad), developed & maintained on iOS by [Karthik (K007-K)](https://github.com/K007-K).**<br>
Open-source YouTube Music client · Hi-Res Lossless add-ons · Home &amp; Lock Screen widgets · Google Drive backup · Automix · Listen Together.

<br>

[![Website](https://img.shields.io/badge/website-bitchord--ios.vercel.app-000000?style=for-the-badge&logo=vercel&logoColor=white)](https://bitchord-ios.vercel.app)
[![Discord](https://img.shields.io/badge/Discord-Join_Community-5865F2?style=for-the-badge&logo=discord&logoColor=white)](https://discord.gg/pDdKfrdHY6)
[![Release](https://img.shields.io/github/v/release/K007-K/BitChord?style=for-the-badge&label=release&color=2F81F7)](https://github.com/K007-K/BitChord/releases/latest)
[![License](https://img.shields.io/badge/license-GPL--3.0-E8743B?style=for-the-badge)](LICENSE)
[![Platforms](https://img.shields.io/badge/iOS_17+-F5263F?style=for-the-badge)](#download)

[![Swift](https://img.shields.io/badge/SwiftUI-F05138?logo=swift&logoColor=white)](App)
[![WidgetKit](https://img.shields.io/badge/WidgetKit-0071E3?logo=apple&logoColor=white)](App/BitChordWidget)
[![AppIntents](https://img.shields.io/badge/AppIntents-34C759?logo=apple&logoColor=white)](App/BitChord/Intents)

**[Website](https://bitchord-ios.vercel.app)** · **[Discord](https://discord.gg/pDdKfrdHY6)** · **[Download](#download)** · **[Features](#features)** · **[Install](#install)** · **[Build from source](#build-from-source)** · **[Contributing](#contributing)** · **[Disclaimer](#disclaimer--legal-notice)**

<br>

<img src=".github/assets/showcase.png" alt="BitChord on iPhone — Now Playing, Lyrics and Artist view" width="900">

<br>

</div>

> [!IMPORTANT]
> BitChord for iPhone is developed and maintained by [K007-K](https://github.com/K007-K), extending an initial base iOS port by [maanya145](https://github.com/maanya145/BitChord-iOS) derived from [BitChord](https://github.com/kushagrasinghx/BitChord) by [Kushagra Singh](https://github.com/kushagrasinghx). It is not affiliated with, endorsed by, or connected to YouTube or Google in any way. Use it at your own discretion.

## Download

<div align="center">

<a href="https://github.com/K007-K/BitChord/releases/latest"><img src="https://img.shields.io/badge/Download_IPA-v1.8.0-2F81F7?style=for-the-badge&logo=apple&logoColor=white" alt="Download IPA" height="52"></a>

<sub><b>iPhone &amp; iPad:</b> sideload IPA for iOS 17 or later &nbsp;·&nbsp; Install via AltStore / SideStore (live widgets), FlareStore or eSign &nbsp;·&nbsp; In-app updater included</sub>

</div>

The IPA is attached to the [latest release](https://github.com/K007-K/BitChord/releases/latest). Once installed, go to **Settings → Updates → Check for Updates** to download future versions directly from within the app — no Mac needed after the first install.

## Features

<table>
<tr>
<td width="50%" valign="top">

<h3>Playback</h3>

<ul>
  <li><b>Search, browse and play</b> anything available on YouTube Music across home, explore, charts, radio mixes, and playlists.</li>
  <li><b>Hi-Res lossless &amp; Dolby Atmos</b> — FLAC/ALAC and immersive mixes from configured add-on sources, with YouTube Music as fallback.</li>
  <li><b>Gapless playback with true crossfade</b>, adjustable <code>0–12s</code>.</li>
  <li><b>Pure Audio Mode</b> — listen at normal speed with effects and transitions off, then restore your saved settings with one switch.</li>
  <li><b>Automix</b> — DJ-style transitions with built-in tempo analysis and audio processing.</li>
  <li><b>Playlist suggestions</b> — discover songs to add to playlists you own or import.</li>
  <li><b>Offline downloads</b> — choose Auto, Opus or AAC for new YouTube downloads. Save tracks with embedded metadata and lyrics, and keep liked songs and playlists synced automatically.</li>
  <li><b>Local &amp; network library</b> — import files from the Files app or stream directly from <b>SMB</b> and <b>WebDAV</b> shares.</li>
  <li><b>Background &amp; Apple playback</b> — Lock Screen, Control Center, Dynamic Island, and <b>CarPlay</b> integration.</li>
  <li><b>Apple-like lyrics animation</b> — credit to <a href="https://github.com/binimum/am-lyrics">binimum</a>.</li>
</ul>

<h3>Connectivity &amp; Accounts</h3>

<ul>
  <li><b>Sign in with your Google account</b> for personalized feeds, library sync, and multi-channel profile switching.</li>
  <li><b>Listen Together</b> — host or join live listening parties synced across iOS and Android via code, link, or QR.</li>
  <li><b>Google Drive &amp; offline backup</b> — back up and restore your library, history, Replay stats, and settings.</li>
  <li><b>Discord Rich Presence</b> — in-app sign-in with live track, artist, album, progress, and optional audio quality specs.</li>
  <li><b>Scrobbling</b> to <b>Last.fm</b> and <b>ListenBrainz</b> with offline queuing.</li>
  <li><b>Pluggable add-on sources</b> — add, test, health-check, enable/disable, and reorder audio sources (available in <a href="https://discord.gg/pDdKfrdHY6">our Discord</a>).</li>
  <li><b>In-app updates</b> — <b>Settings → Updates → Check for Updates</b> downloads new IPA releases right inside BitChord.</li>
</ul>

</td>
<td width="50%" valign="top">

<h3>Experience</h3>

<ul>
  <li><b>Customizable Home</b> — reorder or hide sections, filter by category and use Speed dial to revisit recent music.</li>
  <li><b>Now Playing</b> — choose a font and player theme, then control Shuffle, Repeat, AutoPlay and AutoMix from the queue.</li>
  <li><b>Animated album canvas</b> — play available Spotify Canvas animations in Now Playing and save them with downloads for offline listening.</li>
  <li><b>Word-synced lyrics</b> — word/syllable-level highlighting, line-synced fallback, real-time translation, timing offset control, <b>Best Part</b> jump, and shareable lyric cards.</li>
  <li><b>Lyrics providers</b> — <b>BiniLyrics</b>, <b>BetterLyrics</b>, <b>LyricsPlus</b>, <b>SimpMusic</b>, <b>Unison</b>, <b>YouTube Captions</b>, <b>YouTube Music</b>, <b>Megalobiz</b>, <b>KuGou</b>, <b>LRCLIB</b>, and <b>Genius</b> fallback.</li>
  <li><b>Dynamic, artwork-driven theming</b> — mesh gradients and adaptive colors extracted from album art.</li>
  <li><b>Liquid Glass UI</b> — native SwiftUI translucent floating dock, sheets, and playback controls crafted for <b>iPhone &amp; iPad</b>.</li>
  <li><b>Home &amp; Lock Screen widgets</b> — 4 Home sizes across 4 styles (<b>Artwork · Glass · Vinyl · Minimal</b>) with transparent wallpaper placement, plus 5 Lock Screen styles.</li>
  <li><b>Replay stories</b> — listening stats by period with animated story cards and shareable posters.</li>
  <li><b>Share Extension &amp; App Intents</b> — open YouTube / YouTube Music links in BitChord and control playback via Siri &amp; Shortcuts.</li>
</ul>

<h3>Controls &amp; Tweaks</h3>

<ul>
  <li><b>Per-network audio quality</b> — separate quality ceilings for Wi-Fi and mobile data.</li>
  <li><b>Playback speed &amp; silence skip</b> — adjustable playback speed (<code>0.5×–2.0×</code>) and skip silence.</li>
  <li><b>Sleep timer</b> — fixed presets or &ldquo;stop after this track&rdquo;.</li>
  <li><b>Parametric Equalizer &amp; DSP</b> — 7-band EQ (<code>±12 dB</code>), tone pad, loudness normalization, and stereo widening.</li>
  <li><b>Queue &amp; library tools</b> — swipe-to-remove queue items, drag-and-drop playlist reordering, multi-select actions with undo, and in-playlist search.</li>
  <li><b>Stats for nerds</b> — codec, bit depth, sample rate, and full audio pipeline inspection from Now Playing, plus custom app icons.</li>
</ul>

</td>
</tr>
</table>

## Install

For automatic update checks in AltStore Classic, SideStore or FlareStore, add the [BitChord source](https://bitchord-ios.vercel.app/apps.json) in your sideloading app.

### AltStore / SideStore (Recommended for live widgets)

1. Download the IPA from the [latest release](https://github.com/K007-K/BitChord/releases/latest).
2. Add and install it via AltStore or SideStore.
3. Home Screen &amp; Lock Screen widgets show **live now-playing data** because the App Group entitlement is preserved.

### eSign (Mac-free / free certificate)

1. Download the IPA from the [latest release](https://github.com/K007-K/BitChord/releases/latest).
2. Import into [eSign](https://esign.yyyue.xyz/) and install.
3. Open BitChord → **Settings → Updates → Check for Updates** for future updates.

> [!NOTE]
> Free eSign certificates strip the App Group entitlement, so Home &amp; Lock Screen widgets display a styled placeholder instead of live track data. Everything else in the app works fully.

## Build from Source

### Requirements

- macOS with **Xcode 16 or later** (CI builds &amp; tests with **Xcode 26** on `macos-26`).
- An Apple Developer account (free tier works for local builds and device installs).

### Steps

```sh
git clone https://github.com/K007-K/BitChord.git
cd BitChord
open BitChord.xcworkspace
```

Select the `BitChord` scheme, choose your device or simulator, and build (⌘B). Sign in with your Apple account in Xcode if prompted — a free account is enough.

> [!NOTE]
> The project uses a local ONNX Runtime stub so the build works without the upstream Swift package. No extra steps needed.

<details>
<summary><b>Google Drive sign-in and release packaging</b></summary>

For Drive backup, enable the Drive API and create an iOS OAuth client for the app's bundle identifier in Google Cloud. Download the client plist and copy these values into the gitignored `Local.xcconfig` at the repository root.

| Xcode setting | Value from the iOS plist |
| --- | --- |
| `GOOGLE_DRIVE_CLIENT_ID` | `CLIENT_ID` |
| `GOOGLE_DRIVE_CALLBACK_SCHEME` | `REVERSED_CLIENT_ID` |

Use one `SETTING = value` line per entry. Keep the downloaded plist outside the repository. Local builds can run without these settings, with Drive sign-in unavailable.

For a sideload release, run `scripts/make-ipa.sh`. It checks the packaged client ID and callback scheme before saving the IPA to `build/`. The manual unsigned build below skips this check.

</details>

<details>
<summary><b>Build unsigned IPA (for eSign)</b></summary>

<br>

```sh
xcodebuild \
  -workspace BitChord.xcworkspace \
  -scheme BitChord \
  -configuration Release \
  -destination "generic/platform=iOS" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  build
```

Then wrap the `.app` in a `Payload/` folder and zip it as `.ipa`.

</details>

<details>
<summary><b>Last.fm browser sign-in for self-hosted builds</b></summary>

Register an application with Last.fm. Set its HTTPS callback to the production host serving `/api/lastfm`. Add `LASTFM_RELAY_HOST` (hostname only) to the ignored `Local.xcconfig` or pass it to Xcode. Without a relay host, the app opens personal API settings directly.

Configure the following environment variables for the Vercel function in `api/lastfm.js`.

- Store `LASTFM_API_KEY` and `LASTFM_API_SECRET` as server-side secrets. Keep the service credentials out of Xcode and the IPA.
- Set `LASTFM_AUTH_URL` to the Last.fm browser authorization endpoint and `LASTFM_API_URL` to its HTTPS 2.0 API endpoint.
- Set `LASTFM_CALLBACK_URL` to the registered HTTPS callback and `LASTFM_RETURN_URL` to the app’s `bitchord` scheme with host `lastfm-auth`.

Redeploy after configuration. Rotating the key or secret requires managed accounts to reconnect. Personal API credentials and existing direct sessions stay on the device.

</details>

<details>
<summary><b>Optional Listen Together server</b></summary>

<br>

The app does not ship with a hosted Listen Together service. Enter a compatible server URL in **Settings → Listen Together**, or leave it blank to use the default community server.

</details>

<details>
<summary><b>Bundled Automix models</b></summary>

<br>

The app bundles Beat This! and Open-Unmix ONNX files. The local runtime stub disables ONNX inference, so Automix uses its built-in tempo and audio processing fallbacks.

</details>

## Contributing

Bug reports, ideas and pull requests are welcome in [Issues](https://github.com/K007-K/BitChord/issues) and [Pull requests](https://github.com/K007-K/BitChord/pulls). Please include your device, iOS version, and BitChord version (shown in **Settings → Updates**).

<div align="center">

**iOS developer and maintainer · Karthik (K007-K)**

<a href="https://github.com/K007-K"><img src="https://github.com/K007-K.png" width="64" height="64" style="border-radius:50%" alt="K007-K"></a>

</div>

## Disclaimer & Legal Notice

BitChord is an independent, unofficial third-party music player and client. It is not affiliated with or endorsed by Google LLC, YouTube Music, or the providers of any configured sources.

- **No Media Hosting:** BitChord does not operate a hosted music catalog. It plays local libraries and accesses configured sources and third-party services; downloads are stored on the listener's device.
- **Fair Use & API Usage:** BitChord is created for personal, research, educational and fair-use purposes. It does not grant rights to music or other content. You are responsible for ensuring your use complies with applicable copyright law and the terms of the services and APIs you choose to access, including YouTube and YouTube Music.
- **No warranty and limitation of liability:** The software is provided without warranty and liability is limited as stated in Sections 15 and 16 of [`LICENSE`](LICENSE).
- **Copyleft:** GPLv3 allows redistribution, including for a fee, subject to its terms. Distributors of GPLv3-covered binaries must meet the corresponding-source and notice requirements.

## Credits and Licenses

- **iOS developer and maintainer** — [Karthik (K007-K)](https://github.com/K007-K). Copyright © 2026 Karthik (K007-K) for his original iOS contributions, including widgets, integrations and release tooling.
- **Original Android project** — [Kushagra Singh and BitChord contributors](https://github.com/kushagrasinghx/BitChord) (GPLv3).
- **Initial iOS port** — [Maanya Patel (maanya145)](https://github.com/maanya145/BitChord-iOS) (GPLv3).
- **Animated artwork and storefront fixes** — Pradeep Naru (pradeep-git-dev).

YouTube stream extraction uses [InnerTubeX](https://github.com/MetrolistGroup/innertubex). Some analyzer code was ported from [Orchard](https://github.com/SFG5453/Orchard) by SFG545 through BitChord's Android implementation; those files retain their AGPLv3 terms. The upstream README credits [binimum/am-lyrics](https://github.com/binimum/am-lyrics) for the Apple-like lyrics animation; that credit is preserved here.

[AMSMB2](https://github.com/amosavian/AMSMB2) and libsmb2 provide SMB access under LGPL v2.1. Automix bundles the Beat This! (CPJKU) and Open-Unmix (Inria/SigSep) models. The current build uses a local stub in place of Microsoft's ONNX Runtime.

## License

The project is licensed under the **GNU General Public License v3.0 (GPLv3)**; see [`LICENSE`](LICENSE). Some files and bundled dependencies carry additional or separate terms. Read [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md) and individual source headers before redistributing or modifying those components.

Binary releases: every GitHub release is built from its tagged commit, and that tag's source archive is the Corresponding Source (GPLv3 §6).

Read the bundled notices offline in **Settings → About & Developer → Credits & Licenses**. For the source corresponding to a release, select that version's tag on GitHub.
