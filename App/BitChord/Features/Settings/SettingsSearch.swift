import BitChordCore
import Foundation
import UIKit

// Ports SettingsSearch / SettingsGroupScope / SearchableSettingsGroup from ui/screens/SettingsSheet.kt.
//
// Android decided which rows answered the query while composing them; here the same decision is a
// value (`SettingsCatalog.groups`) the screen renders, so the filtering is testable without a view.

/// What is typed into the search field, and whether a group, a row, or anything at all answered.
///
/// A blank query matches everything, so the screen with the field untouched is the screen as it
/// was before there was a field.
struct SettingsSearch {
    /// Trimmed, because a trailing space is a typo rather than a search for something ending in one
    /// — and on a phone keyboard it is one keystroke away from every word typed.
    let needle: String

    init(_ query: String) {
        needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isBlank: Bool { needle.isEmpty }

    /// Whether any of `keywords` contains the query, ignoring case (and, as iOS search does,
    /// diacritics). The group header counts for every row beneath it: searching "playback" turns up
    /// the playback group entire, not nothing at all.
    func matches(_ keywords: [String?]) -> Bool {
        guard !needle.isEmpty else { return true }
        return keywords.contains { keyword in
            guard let keyword else { return false }
            return keyword.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

/// Every row on the Settings screen, in Android's order.
///
/// Rows Android draws that iOS can't honour are left out, per PORTING.md §3: Output precision and
/// Prefer USB DAC (Android output rules), Stop music on close (iOS has
/// no task-removed callback for a playing audio app), the whole Performance group (ProMotion is the
/// system's) and the whole Local music group (MediaStore scanning; Files imports live on the
/// Downloads screen).
enum SettingsRowID: String, CaseIterable, Hashable {
    // No header: the account and the party.
    case account, listenTogether
    // Audio quality
    case source, networkProxy, onWifi, onMobileData, adaptiveQuality, dolbyAtmos, youtubeAudioCodec, directSourceStream
    // Downloads
    case downloadQuality, downloadWifiOnly, exportCompatibleDownloads, downloadCanvas,
         keepLikedDownloaded, autoSyncPlaylists, syncedPlaylists, syncNow
    // Playback
    case pureAudio, preferMusicOnly, loudnessNormalization, loudnessOffOnSpeaker, crossfade, automix,
         automixPerformance, skipSilence, hapticFeedback, musicHaptics, sleepTimerFadeOut, bluetoothAutoPlay, spatialAudio, equalizer
    // Appearance
    case driftingBackdrop, bassPulse, backdropLowPower
    case hideLibraryArtists, hideLibrarySubscriptions, hideLibraryPodcasts
    case theme, pureBlack, appFont, reduceAnimation, liquidGlass, glassPerformance, progressiveBlur, reduceDynamicBlur, disableBlendEffects, showListenTogetherButton,
         fullScreenCoverArt, portraitCoverArt, fullScreenDetailCover, showTotalDuration, playerTheme,
         animatedCoverArt, animatedCoverCellular, spotifyCanvas, lyricsCanvasBlur, disableArtistVideo,
         artistSignatures, signatureAPIURL, syncedLyrics, hideLyricsPreview, lyricsBlur, lyricsCharacterSync, lyricsSources, translationLanguage
    // Content Preferences
    case pureYouTube, recommendationsCountry, recommendationsLanguage
    case customizeHome, homeSpeedDial, hideHomeChips, hideRecents, hideHomeVideos, hideTopPicks, hideHomeMoods, squareVideoThumbnails
    // Storage
    case cachedSongs, showCacheFolder, localMusicFolder, filterNonMusicAudio, appleMusicLibrary, songCacheLimit, clearSongCache, clearImageCache
    // Your data
    case googleDriveBackup, replay, workOutGenres, exportData, importData
    // Miscellaneous
    case swipeSongsToQueue
    case playNextOnSwipe, dontRepeatSongs, hideVolumeBar, hidePlayerHandle, keepScreenOn,
         hideStatusBarInPlayer, showQueueHistory, hideSongStatus
    // Language
    case appLanguage
    // Widgets
    case widgets
    // Check for Updates
    case checkForUpdates
    // About
    case about
    // Advanced
    case smartVersionAlignment, showBestPart, showNerdStats, appAnalytics, appIcon, keepDiagnosticLog, smoothnessLog, shareDiagnosticLog
}

/// The pages opened from the Settings hub, grouped by what they're for (the "clean iOS list"
/// redesign). Every setting lives on exactly one page; Lossless sources, Widgets, Language,
/// Updates and About open their own screens straight from the hub.
enum SettingsCategory: String, CaseIterable, Hashable, Identifiable {
    case sound
    case playback
    case home
    case nowPlaying
    case look
    case downloads
    case storage
    case backup
    case connections
    case advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sound: "Sound quality"
        case .playback: L10n.playback
        case .home: "Home and recommendations"
        case .nowPlaying: "Now Playing and lyrics"
        case .look: "Look and feel"
        case .downloads: "Downloads and offline"
        case .storage: L10n.storage
        case .backup: "Backup and sync"
        case .connections: "Connections"
        case .advanced: "Advanced and logs"
        }
    }

    /// The hub row's one-line description, and the line under the page's title.
    var summary: String {
        switch self {
        case .sound: "Wi-Fi, mobile data, Dolby Atmos, where music comes from"
        case .playback: "Crossfade, Automix, loudness, EQ, queue"
        case .home: "Pure YouTube, country, sections"
        case .nowPlaying: "Player look, lyrics, animated covers"
        case .look: "Theme, font, app icon, motion"
        case .downloads: "Quality, liked songs, playlist sync"
        case .storage: "Song cache, your own music"
        case .backup: "Google Drive, export, Replay"
        case .connections: "Account, Listen Together, Discord, Last.fm"
        case .advanced: "Diagnostic log, alignment, analytics"
        }
    }

    var symbol: String {
        switch self {
        case .sound: "waveform"
        case .playback: "play.fill"
        case .home: "house.fill"
        case .nowPlaying: "quote.bubble.fill"
        case .look: "circle.lefthalf.filled"
        case .downloads: "arrow.down.circle.fill"
        case .storage: "internaldrive.fill"
        case .backup: "icloud.fill"
        case .connections: "link"
        case .advanced: "wrench.and.screwdriver.fill"
        }
    }
}

/// One searchable setting: what somebody might type looking for it, and whether it is drawn as
/// part of the row above it (Android's `divided = false`) rather than as a setting of its own.
struct SettingsRowSpec: Hashable, Identifiable {
    let id: SettingsRowID
    let keywords: [String]
    var isSubRow = false
}

/// One group of rows under an optional header.
struct SettingsGroupSpec: Hashable, Identifiable {
    let id: String
    var header: String?
    var rows: [SettingsRowSpec]
    /// The page the group sits on; nil for rows the hub opens directly (Widgets, Updates,
    /// Language, About), which are listed only so search finds them.
    var page: SettingsCategory? = nil
}

/// Settings and window capabilities shared by category pages and search results.
struct SettingsVisibility: Hashable {
    /// Automix picks its own overlap, so the crossfade slider goes while it is on.
    var automix = false
    /// The player uses a centered sleeve in wide iPad windows regardless of the saved preference.
    var fullScreenCoverArt = true
    var fullBleedArtwork = true
    /// The cellular and Spotify rows only mean something while animated covers are on.
    var animatedCanvas = true
    var artistSignatures = false
    /// The lyrics blur, sources and translation rows only mean something while synced lyrics are on.
    var syncedLyrics = true
    /// The app icon row only where the system can change the icon: not on Mac Catalyst, which
    /// keeps one Dock icon.
    var alternateIcons = true
    /// Sharing the log file only means something while it is being kept.
    var diagnosticLog = true
    /// Shows manual offline sync when liked-song or playlist auto-sync is enabled.
    var offlineSyncEnabled = false
}

/// The Settings screen's rows, grouped and filtered.
enum SettingsCatalog {
    /// The sections of one page, with their own headers.
    static func groups(for category: SettingsCategory, visibility: SettingsVisibility) -> [SettingsGroupSpec] {
        allGroups(visibility: visibility).filter { $0.page == category }
    }

    /// Every group that has a row answering `search`, with only those rows, in Android's order. An
    /// empty result is the "no settings match" state.
    static func groups(visibility: SettingsVisibility, search: SettingsSearch) -> [SettingsGroupSpec] {
        allGroups(visibility: visibility).compactMap { group in
            var filtered = group
            filtered.rows = group.rows.filter { search.matches([group.header, group.page?.title] + $0.keywords) }
            // Results say which page each comes from: "Playback · Between songs".
            filtered.header = [group.page?.title, group.header].compactMap { $0 }.joined(separator: " · ")
            if filtered.header?.isEmpty == true { filtered.header = nil }
            return filtered.rows.isEmpty ? nil : filtered
        }
    }

    /// Every group and row that exists for these switches, before any search.
    static func allGroups(visibility v: SettingsVisibility) -> [SettingsGroupSpec] {
        func row(_ id: SettingsRowID, _ title: String, _ extra: String..., sub: Bool = false) -> SettingsRowSpec {
            SettingsRowSpec(id: id, keywords: [title] + extra, isSubRow: sub)
        }
        var playback = [
            row(.pureAudio, "Pure Audio Mode", "output", "usb", "dac", "bit-perfect", "sample rate", "bypass", "DSP"),
            row(.preferMusicOnly, L10n.preferMusicOnly, "video", "audio", "music video"),
            row(.loudnessNormalization, L10n.loudnessNormalization, L10n.loudnessOffOnSpeaker,
                "loudness", "volume", "normalize", "replaygain", "lufs", "speaker"),
            row(.loudnessOffOnSpeaker, L10n.loudnessOffOnSpeaker, L10n.loudnessNormalization,
                "loudness", "speaker", "normalize", sub: true),
        ]
        if !v.automix {
            playback.append(row(.crossfade, L10n.crossfade, "fade", "gapless"))
        }
        playback += [
            row(.automix, L10n.automix, "crossfade", "smart fade", "mix"),
            row(.automixPerformance, L10n.automixPerformance, "cpu", "battery"),
            row(.skipSilence, L10n.skipSilence, "silence"),
            row(.hapticFeedback, L10n.hapticFeedback, L10n.hapticFeedbackSubtitle,
                "haptics", "vibration", "vibrate", "touch", "feedback", "buzz"),
        ]
        if #available(iOS 18.0, *), UIDevice.current.userInterfaceIdiom == .phone {
            playback.append(row(.musicHaptics, L10n.tr("music_haptics"), "accessibility", "song haptics", "vibration"))
        }
        playback += [
            row(.sleepTimerFadeOut, L10n.sleepTimerFadeOut, L10n.sleepTimer, "sleep timer", "fade out", "fade-out"),
            row(.bluetoothAutoPlay, L10n.bluetoothAutoPlay, L10n.bluetoothAutoPlaySubtitle,
                "bluetooth", "autoplay", "auto play", "resume", "airpods", "headphones", "speaker"),
            row(.spatialAudio, L10n.spatialAudio, "surround", "3d"),
            row(.equalizer, L10n.equalizer, "eq", "bass", "treble"),
        ]

        var appearance = [
            row(.theme, L10n.theme, "dark mode", "light mode"),
            row(.pureBlack, SettingsWords.pureBlackTitle, SettingsWords.pureBlackSubtitle, "oled", "black", "amoled", "nero", "dark"),
            row(.appFont, L10n.appFont, L10n.fontDefault, L10n.fontLegacy, "font", "typography", "weight", "text"),
            row(.playerTheme, L10n.playerTheme, L10n.legacyMeshGradient, L10n.playerThemeSimple, L10n.playerThemeDefault, L10n.playerThemeLegacy,
                "player", "background", "mesh", "gradient", "legacy", "simple", "blur"),
            row(.driftingBackdrop, SettingsWords.driftTitle, SettingsWords.driftSubtitle, "backdrop", "background", "moving", "drift", "liquid"),
            row(.bassPulse, SettingsWords.bassPulseTitle, SettingsWords.bassPulseSubtitle, "bass", "beat", "pulse", "swell", sub: true),
            row(.backdropLowPower, SettingsWords.backdropLowPowerTitle, SettingsWords.backdropLowPowerSubtitle, "low power", "battery", sub: true),
            row(.reduceAnimation, L10n.reduceAnimation, "motion"),
            row(.liquidGlass, L10n.liquidGlass, L10n.liquidGlassSubtitle, "glass", "frosted", "blur", "performance"),
            row(.progressiveBlur, L10n.tr("progressive_blur"), "glass", "blur", "status bar", "scroll"),
            row(.reduceDynamicBlur, L10n.reduceDynamicBlur, "blur", "performance"),
            row(.disableBlendEffects, L10n.disableBlendEffects, L10n.disableBlendEffectsSubtitle, "blend", "tint", "menu", "player"),
            row(.showListenTogetherButton, L10n.showListenTogetherButton, L10n.listenTogether, "player", "party", "jam"),
        ]
        if #available(iOS 26.0, *), let index = appearance.firstIndex(where: { $0.id == .liquidGlass }) {
            appearance.insert(row(.glassPerformance, L10n.tr("glass_performance"), "glass", "performance", "frosted"), at: index + 1)
        }
        if v.fullScreenCoverArt {
            appearance.append(row(.fullScreenCoverArt, L10n.fullScreenCoverArt, "artwork", "player", "portrait", "4:3", "3:4"))
            if v.fullBleedArtwork {
                appearance.append(row(.portraitCoverArt, SettingsWords.portraitCoverTitle, SettingsWords.portraitCoverSubtitle, "4:3", "3:4", "portrait", "artwork", "cover", sub: true))
            }
        }
        appearance += [
            row(.fullScreenDetailCover, L10n.fullScreenDetailCover, "artwork", "album", "playlist", "cover"),
            row(.showTotalDuration, L10n.showTotalDuration, L10n.showTotalDurationSubtitle,
                "player", "progress bar", "seek bar", "remaining time", "duration", "song length"),
            // Carries the keywords of the rows that only appear once it is on, so searching
            // "spotify" with animated covers off turns up the switch that brings that row back.
            row(.animatedCoverArt, L10n.animatedCoverArt, "canvas", "video", "spotify", L10n.disableSpotifyCanvas),
        ]
        if v.animatedCanvas {
            appearance += [
                row(.animatedCoverCellular, L10n.animatedCoverCellular, "canvas", "cellular", sub: true),
                row(.spotifyCanvas, L10n.integrateSpotifyCanvas, "spotify", "canvas", L10n.disableSpotifyCanvas,
                    L10n.spotifyCanvasAutoHide, L10n.prioritizeSpotifyCanvas, sub: true),
                row(.lyricsCanvasBlur, L10n.lyricsCanvasBlur, "lyrics", "canvas", "blur", "background", sub: true),
            ]
        }
        appearance.append(row(.disableArtistVideo, L10n.disableArtistVideo, L10n.disableArtistVideoSubtitle,
                              "artist", "video", "motion", "loop", "top picks"))
        appearance.append(row(.artistSignatures, L10n.tr("artist_signatures"), "autograph", L10n.tr("artist_signatures_url")))
        if v.artistSignatures {
            appearance.append(row(.signatureAPIURL, L10n.tr("artist_signatures_url"), L10n.tr("artist_signatures"), sub: true))
        }
        appearance.append(row(.syncedLyrics, L10n.syncedLyrics, "lyrics", "translation", "lrclib", L10n.hideLyricsPreview))
        if v.syncedLyrics {
            appearance += [
                row(.hideLyricsPreview, L10n.hideLyricsPreview, "lyrics preview", "player", "progress bar", sub: true),
                row(.lyricsBlur, L10n.blurUnfocusedLyrics, "lyrics", "blur"),
                row(.lyricsCharacterSync, SettingsWords.letterSyncTitle, SettingsWords.letterSyncSubtitle,
                    "lyrics", "word", "letter", "karaoke", "apple music"),
                row(.lyricsSources, L10n.lyricsSources, "lyrics", "lrclib"),
                row(.translationLanguage, L10n.translationLanguage, "lyrics", "translate"),
            ]
        }

        func group(_ id: String, _ page: SettingsCategory?, _ header: String?, _ rows: [SettingsRowSpec]) -> SettingsGroupSpec {
            SettingsGroupSpec(id: id, header: header, rows: rows, page: page)
        }
        func pick(_ list: [SettingsRowSpec], _ ids: [SettingsRowID]) -> [SettingsRowSpec] {
            ids.compactMap { id in list.first { $0.id == id } }
        }

        // Rows built above whose visibility depends on switches, split across the new pages.
        let soundRows = playback.filter { [.pureAudio, .preferMusicOnly, .loudnessNormalization, .loudnessOffOnSpeaker, .spatialAudio, .equalizer].contains($0.id) }
        let betweenSongs = pick(playback, [.crossfade, .automix, .automixPerformance, .skipSilence])
        let playbackMore = pick(playback, [.sleepTimerFadeOut, .bluetoothAutoPlay, .hapticFeedback, .musicHaptics])
        let lookRows = pick(appearance, [.theme, .pureBlack, .appFont, .fullScreenDetailCover])
        let motionRows = pick(appearance, [.liquidGlass, .glassPerformance, .progressiveBlur, .reduceAnimation, .reduceDynamicBlur, .disableBlendEffects])
        let playerRows = pick(appearance, [.playerTheme, .driftingBackdrop, .bassPulse, .backdropLowPower, .fullScreenCoverArt, .portraitCoverArt, .showTotalDuration, .showListenTogetherButton])
        let coverRows = pick(appearance, [.animatedCoverArt, .animatedCoverCellular, .spotifyCanvas, .lyricsCanvasBlur,
                                          .disableArtistVideo, .artistSignatures, .signatureAPIURL])
        let lyricsRows = pick(appearance, [.syncedLyrics, .hideLyricsPreview, .lyricsBlur, .lyricsCharacterSync, .lyricsSources, .translationLanguage])

        return [
            // Sound quality
            group("streaming", .sound, "Streaming", [
                row(.onWifi, L10n.onWifi, "wi-fi", "streaming quality", "audio quality", "hi-res", "lossless"),
                row(.onMobileData, L10n.onMobileData, "cellular", "streaming quality", "audio quality"),
                row(.adaptiveQuality, SettingsWords.adaptiveQualityTitle, SettingsWords.adaptiveQualitySubtitle,
                    "adapt", "connection", "slow", "signal", "buffering", "stutter", "data"),
                row(.dolbyAtmos, L10n.dolbyAtmos, "surround", "e-ac-3", "spatial"),
            ]),
            group("soundSources", .sound, "Where music comes from", [
                row(.source, L10n.source, L10n.sourcesSubtitle, L10n.tr("addon_proxy"), "lossless sources", "addon", "add-on",
                    "lossless", "proxy", "http", "socks5", "muzo"),
                row(.networkProxy, L10n.tr("network_proxy"), "http", "socks5", "routing", "youtube"),
                row(.directSourceStream, L10n.directSourceStream, L10n.directSourceStreamSubtitle, "addon", "lossless", "atmos", "youtube", "fallback"),
                row(.youtubeAudioCodec, L10n.youtubeAudioCodec, L10n.youtubeAudioCodecSubtitle, "opus", "aac", "webm", "m4a", "format", "codec", "youtube"),
            ]),

            // Playback
            group("betweenSongs", .playback, "Between songs", betweenSongs + [
                row(.dontRepeatSongs, L10n.dontRepeatSongs, "radio", "suggestions", "autoplay"),
            ]),
            group("playbackSound", .playback, "Sound", soundRows),
            group("queue", .playback, "Queue and song lists", [
                row(.swipeSongsToQueue, "Swipe songs to queue", "swipe", "queue", "scroll"),
                row(.playNextOnSwipe, L10n.playNextOnSwipe, "swipe", "queue"),
                row(.showQueueHistory, L10n.showQueueHistory, "player", "queue", "history", "previously played"),
                row(.hideSongStatus, L10n.hideSongStatus, "player", "playing from", "played by"),
            ]),
            group("playbackMore", .playback, "More", playbackMore),

            // Home and recommendations
            group("recommendations", .home, "Recommendations", [
                row(.pureYouTube, RecommendationsText.pureTitle, RecommendationsText.pureSubtitle,
                    "youtube", "recommendations", "home", "autoplay", "radio", "feed"),
                row(.recommendationsCountry, RecommendationsText.countryTitle, "country", "region", "india",
                    "youtube", "recommendations"),
                row(.recommendationsLanguage, RecommendationsText.languageTitle, "language", "tamil", "english",
                    "youtube", "recommendations"),
            ]),
            group("homeLayout", .home, "Layout", [
                row(.customizeHome, L10n.customizeHome, L10n.customizeHomeSubtitle,
                    "home", "feed", "sections", "reorder", "layout", "visibility"),
                row(.homeSpeedDial, L10n.speedDial, L10n.speedDialSubtitle, L10n.shelfListenAgain,
                    "speed dial", "listen again", "most played", "grid", "feed", "home"),
                row(.hideHomeChips, L10n.hideHomeChips, SettingsWords.hideHomeChipsSubtitle, "chips", "categories", "filters", "mood", "genre", "feed", "home"),
            ]),
            group("homeShowHide", .home, "Show or hide", [
                row(.hideRecents, L10n.hideRecents, SettingsWords.hideRecentsSubtitle, "recent", "history", "feed", "home"),
                row(.hideTopPicks, BrowseStrings.hideTopPicks, "top picks", "recommendations", "feed", "home"),
                row(.hideHomeMoods, L10n.hideHomeMoods, SettingsWords.hideHomeMoodsSubtitle, "mood", "feed", "home"),
                row(.hideHomeVideos, L10n.hideHomeVideos, L10n.hideHomeVideosSubtitle, "video", "feed", "home"),
                row(.squareVideoThumbnails, L10n.squareVideoThumbnails, L10n.squareVideoThumbnailsSubtitle,
                    "video", "thumbnail", "cover", "artwork", "player"),
            ]),
            group("libraryShowHide", .home, "Library", [
                row(.hideLibraryArtists, SettingsWords.hideLibraryArtists, SettingsWords.hideLibrarySubtitle, "library", "artists", "hide"),
                row(.hideLibrarySubscriptions, SettingsWords.hideLibrarySubscriptions, SettingsWords.hideLibrarySubtitle,
                    "library", "subscriptions", "channels", "hide"),
                row(.hideLibraryPodcasts, SettingsWords.hideLibraryPodcasts, SettingsWords.hideLibrarySubtitle, "library", "podcasts", "hide"),
            ]),

            // Now Playing and lyrics
            group("player", .nowPlaying, "Player", playerRows + [
                row(.hideVolumeBar, L10n.hideVolumeBar, "volume", "player"),
                row(.hidePlayerHandle, L10n.hidePlayerHandle, L10n.hidePlayerHandleSubtitle,
                    "handle", "dash", "pill", "grabber", "player", "drag indicator"),
                row(.hideStatusBarInPlayer, L10n.hideStatusBarInPlayer, L10n.hideStatusBarInPlayerSubtitle,
                    "status bar", "immersive", "fullscreen", "full screen", "player", "clock", "battery", "signal"),
                row(.keepScreenOn, L10n.keepScreenOn, L10n.keepScreenOnSubtitle,
                    "awake", "display", "timeout", "auto-lock", "auto lock", "autolock", "player"),
                row(.showBestPart, "Best Part button", "best part", "chorus", "skip", "replayed", "highlight"),
                row(.showNerdStats, L10n.showNerdStats, "stats for nerds", "debug", "bitrate", "codec"),
            ]),
            group("animatedCovers", .nowPlaying, "Animated covers and artists", coverRows),
            group("lyrics", .nowPlaying, "Lyrics", lyricsRows),

            // Look and feel
            group("look", .look, nil, lookRows
                  + (v.alternateIcons ? [row(.appIcon, L10n.appIcon, "icon", "launcher", "logo")] : [])),
            group("motion", .look, "Motion and effects", motionRows),

            // Downloads and offline
            group("saving", .downloads, "Saving songs", [
                row(.downloadQuality, L10n.downloadQuality, "offline", "lossless"),
                row(.downloadWifiOnly, L10n.downloadWifiOnly, "wi-fi", "cellular", sub: true),
                row(.exportCompatibleDownloads, L10n.exportCompatibleDownloads, L10n.exportCompatibleDownloadsSubtitle,
                    "aac", "m4a", "opus", "youtube", "format", "codec", "export"),
                row(.downloadCanvas, L10n.downloadCanvas, "canvas", "offline", "animated", "video"),
            ]),
            group("offlineSync", .downloads, "Keep in sync", [
                row(.keepLikedDownloaded, "Keep liked songs downloaded", "liked", "hearts", "offline", "auto download"),
                row(.autoSyncPlaylists, "Keep playlists downloaded", "auto-sync playlists", "playlists", "sync", "offline", "auto download"),
                row(.syncedPlaylists, "Choose playlists", "synced playlists", "playlists", "auto sync", "offline", sub: true),
            ] + (v.offlineSyncEnabled ? [row(.syncNow, "Check downloads now", "sync downloads now", "sync", "liked", "playlists", sub: true)] : [])),

            // Storage
            group("cache", .storage, "Song cache", [
                row(.cachedSongs, DownloadsText.offlineBackup, DownloadsText.offlineBackupSubtitle, "cache", "offline", "songs"),
                row(.songCacheLimit, L10n.songCacheLimit, L10n.songCacheUnlimited, "cache", "space", "unlimited"),
                row(.clearSongCache, L10n.clearSongCache, "cache", "free space"),
                row(.clearImageCache, L10n.clearImageCache, "cache", "artwork", "free space"),
            ]),
            group("ownMusic", .storage, "Your own music", [
                row(.localMusicFolder, L10n.localMusicFolder, DownloadsText.localFolderSubtitle, "local music", "folder", "sync", "files"),
                row(.filterNonMusicAudio, L10n.filterNonMusicAudio, L10n.filterNonMusicAudioSubtitle, "local music", "folder", "podcast", "recording", "wav"),
                row(.appleMusicLibrary, DownloadsText.appleMusicLibrary, DownloadsText.appleMusicLibrarySubtitle, "local music", "apple music", "media library", "sync"),
                row(.showCacheFolder, DownloadsText.showCacheFolder, DownloadsText.showCacheFolderSubtitle, "library", "folder", "cache"),
            ]),

            // Backup and sync
            group("backup", .backup, "Backup", [
                row(.googleDriveBackup, "Back up to Google Drive", "google drive backup", "google", "drive", "cloud", "backup", "sync", "replay"),
                row(.exportData, L10n.exportData, "backup"),
                row(.importData, L10n.importData, "backup", "restore"),
            ]),
            group("replay", .backup, L10n.replay, [
                row(.replay, L10n.replay, "stats", "history", "wrapped"),
                row(.workOutGenres, L10n.workOutGenres, "genre", "replay", "MusicBrainz"),
            ]),

            // Connections
            group("connections", .connections, nil, [
                // The row opens the scrobbling screen, so the services it signs into are worth
                // typing even though none is named on the row.
                row(.account, L10n.accountIntegrations, "account", "sign in", "google", "scrobbling", "last.fm",
                    "listenbrainz", "discord", L10n.tr("spotify_sign_in")),
                row(.listenTogether, L10n.listenTogether, "jam", "party", "sync", "friends"),
            ]),

            // Advanced and logs
            group("advanced", .advanced, nil, [
                row(.keepDiagnosticLog, L10n.keepDiagnosticLog, "debug", "logs", "bug report", "support"),
            ] + (v.diagnosticLog ? [row(.smoothnessLog, SettingsWords.smoothnessLogTitle, SettingsWords.smoothnessLogSubtitle,
                                        "stutter", "frames", "fps", "lag", sub: true),
                                    row(.shareDiagnosticLog, L10n.shareDiagnosticLog, "debug", "logs", "bug report", "support", "export")] : [])
              + [row(.smartVersionAlignment, L10n.smartVersionAlignment, "alignment", "sync", "waveform", "video", "audio", "skit", "intro")]
              + (AppUsageReporter.isConfigured ? [row(.appAnalytics, L10n.appAnalytics, "analytics", "privacy", "usage", "statistics")] : [])),

            // Opened straight from the hub; listed here so search finds them.
            group("widgets", nil, nil, [
                row(.widgets, "Widgets and Live Activity", "widgets", "home screen", "lock screen", "standby", "stand by",
                    "dynamic island", "live activity", "artwork", "glass", "vinyl", "minimal", "now playing"),
            ]),
            group("language", nil, nil, [
                row(.appLanguage, L10n.appLanguage, L10n.language, "locale", "translate"),
            ]),
            group("checkForUpdates", nil, nil, [
                row(.checkForUpdates, "Updates", "check for updates", "update", "version", "download", "install", "ipa", "github"),
            ]),
            group("about", nil, nil, [
                row(.about, "About", "developer", "karthik", "k007-k", "github", "discord", "website", "version", "info", "credits",
                    "maintainer", "licenses", "licences", "open source", "notices", "gpl"),
            ]),
        ]
    }
}
