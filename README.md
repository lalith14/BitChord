<div align="center">

<img src=".github/assets/icon.png" alt="BitChord app icon" width="112" height="112">

# BitChord for iPhone (lalith14's build)

A personal build of [Karthik's BitChord for iOS](https://github.com/K007-K/BitChord), the open-source YouTube Music app with lossless add-ons. Same app, with smoother playback, a simpler Settings screen and a few extras.

**[Install](#install)** · **[What's different](#whats-different)** · **[Credits](#credits)** · **[Disclaimer](#disclaimer)**

</div>

## Install

Add this source to **Feather** (or AltStore / SideStore). New builds appear there automatically:

```
https://raw.githubusercontent.com/lalith14/BitChord/feather-source/source.json
```

Or download the IPA from [Releases](https://github.com/lalith14/BitChord/releases). Needs iOS 17 or later.

## What's different

Everything in Karthik's version (currently v1.7.0), plus:

### Settings that make sense

<img src=".github/assets/lalith-settings.png" alt="The Playback page in the new Settings" width="270" align="right">

- Laid out like the iPhone's own Settings: your account at the top, then 15 pages in 5 groups (Listening, What you see, Offline and data, On your iPhone, Help).
- Every setting has a plain-English name and a one-line description of what it does.
- Search shows which page each result is on.

<br clear="right">

### Playback

- **Songs start fast.** If an add-on is busy ("too many requests"), it's rested for a few minutes and the next one is used, so songs start in about 1 to 2 seconds instead of 12.
- **Add-ons are asked one at a time, in your order.** Your backup copy really is a backup.
- **Fake "lossless" copies are skipped.** A short preview padded with silence is spotted and passed over.
- **Adapt to your connection** (on by default): quality steps down on a slow connection instead of stuttering, then back up.
- **Tamil and English titles** match your add-ons on either half of a two-script title.
- **Even volume and no crackle:** downloaded files use their own ReplayGain tag, and a limiter stops the equaliser and spatial audio from distorting.
- **Recommendations country** for YouTube (set to India by default), and a **Pure YouTube** mode that shows Home exactly as YouTube Music does for your account.

### Look

- **Moving cover colours** behind the player that pulse with the bass (can be turned off).
- **Apple Music-style lyrics**, with letter-by-letter highlighting.
- **Lock Screen:** songs without a moving cover still fill the Lock Screen with their cover, and the Live Activity matches iOS's own style.
- **Pure black (OLED)** option for dark mode.
- **Hide Artists, Subscriptions or Podcasts** in Library.

### Behind the scenes

- Detailed logs (Settings › Advanced and logs) that show what the app did and why, which makes problems quick to find.
- Builds run automatically on GitHub, with Codemagic as a backup, and publish straight to the Feather source.

## Credits

- **[Karthik (K007-K)](https://github.com/K007-K/BitChord)** develops and maintains BitChord for iOS. This build follows his releases.
- **[maanya145](https://github.com/maanya145/BitChord-iOS)** made the first iOS port.
- **[Kushagra Singh](https://github.com/kushagrasinghx/BitChord)** made the original Android BitChord.
- Ideas borrowed from other BitChord-iOS forks, each credited in the code: [tcvrf1266-cell](https://github.com/tcvrf1266-cell/BitChord-iOS) (fake-lossless check, ReplayGain, connection-based quality, pure black), [Rapiel](https://github.com/Rapiel/BitChord-iOS) (peak limiter), [hajimAIM](https://github.com/hajimAIM/BitChord-iOS) (two-script titles), [ACOPS1206](https://github.com/ACOPS1206/BitChord-iOS) (moving backdrop and bass pulse, lyrics motion), [Lxxnnc](https://github.com/Lxxnnc/LanceChord) (Lock Screen cover, landscape cover) and [Duduron](https://github.com/Duduron/BitChord-iOS) (hiding Library rows).

Licensed under [GPL-3.0](LICENSE), the same as BitChord.

## Disclaimer

This is an unofficial, personal build. It is not affiliated with, endorsed by, or connected to YouTube, Google or Apple. Use it at your own discretion.
