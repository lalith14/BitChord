// Frosted floating song context overlay, menu rows, and shared song menu helpers (ports SongActionsMenu.kt).

import AudioCache
import BitChordCore
import Downloads
import InnerTube
import OSLog
import Playback
import PlaybackPolicy
import SwiftUI
import Theming
import UniformTypeIdentifiers

private let songMenuQualityLog = Logger(subsystem: "com.music.bitchord", category: "DownloadQuality")

/// Full-screen smoked frosted overlay for list/card song actions (`HeldContextMenu` on row/card
/// long-press, or `IosMenuPopover` hung directly off a tapped `•••` button) with zero background zoom.
struct FrostedSongMenuOverlay: View {
    let song: Song
    var sourceFrame: CGRect? = nil
    var showsPreviewCard: Bool = true
    var backdrop: OverlayBackdropRenderer.CapturedBackdrop? = nil
    var isExpanded: Bool = true
    var onDismiss: (() -> Void)? = nil

    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var measuredCardSize: CGSize = .zero
    @State private var measuredMenuSize: CGSize = .zero

    var body: some View {
        let dark = settings.themeMode.colorScheme.map { $0 == .dark } ?? (systemColorScheme == .dark)
        let reduceBlur = settings.reduceDynamicBlur || reduceTransparency
        let reduceMotion = settings.reduceAnimation || systemReduceMotion
        let hasCard = showsPreviewCard || sourceFrame == nil

        GeometryReader { proxy in
            let isRegularWidth = proxy.size.width >= 680
            let overlayGlobal = proxy.frame(in: .global)
            let localAnchor = sourceFrame.flatMap { rect -> CGRect? in
                guard !rect.isEmpty else { return nil }
                return CGRect(
                    x: rect.minX - overlayGlobal.minX,
                    y: rect.minY - overlayGlobal.minY,
                    width: rect.width,
                    height: rect.height
                )
            }
            let layout = FrostedMenuPlacement.compute(
                containerSize: proxy.size,
                safeInsets: proxy.safeAreaInsets,
                anchor: localAnchor,
                hasCard: hasCard,
                isStation: false,
                measuredCard: measuredCardSize,
                measuredMenu: measuredMenuSize,
                preferredMenuWidth: isRegularWidth ? 290 : 272
            )

            ZStack(alignment: .topLeading) {
                backdropLayer(size: proxy.size, dark: dark, reduceBlur: reduceBlur)
                    .contentShape(Rectangle())
                    .onTapGesture { dismissOverlay() }
                    .gesture(DragGesture(minimumDistance: 16))
                    .accessibilityAction(.escape) { dismissOverlay() }

                if hasCard {
                    let initialCardScale: CGFloat = localAnchor != nil ? 0.95 : 0.88
                    songPreviewCard(dark: dark, reduceBlur: reduceBlur, maxWidth: layout.menuWidth)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                            if size.width > 0, size.height > 0 { measuredCardSize = size }
                        }
                        .scaleEffect(isExpanded || reduceMotion ? 1.0 : initialCardScale, anchor: .center)
                        .opacity(isExpanded ? 1 : 0)
                        .offset(
                            x: isExpanded || reduceMotion ? 0 : layout.travelDx,
                            y: isExpanded || reduceMotion ? 0 : layout.travelDy
                        )
                        .position(x: layout.cardCenterX, y: layout.cardCenterY)
                }

                menuPanel(dark: dark, reduceBlur: reduceBlur, width: layout.menuWidth, maxHeight: layout.maxMenuHeight)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                        if size.width > 0, size.height > 0 { measuredMenuSize = size }
                    }
                    .scaleEffect(
                        isExpanded || reduceMotion ? 1.0 : 0.84,
                        anchor: UnitPoint(x: layout.alignEnd ? 1 : 0, y: layout.menuBelow ? 0 : 1)
                    )
                    .opacity(isExpanded ? 1 : 0)
                    .position(x: layout.menuCenterX, y: layout.menuCenterY)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .inAppLayoutDirection()
    }

    @ViewBuilder
    private func backdropLayer(size: CGSize, dark: Bool, reduceBlur: Bool) -> some View {
        ZStack {
            if let backdrop, !reduceBlur {
                Color(dark ? .black : .white)
                Image(uiImage: backdrop.image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
                Color.black.opacity(dark ? 0.42 : 0.16)
            } else {
                Color.black.opacity(reduceBlur ? (dark ? 0.68 : 0.40) : (dark ? 0.64 : 0.32))
            }
        }
        .opacity(isExpanded ? 1 : 0)
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func songPreviewCard(dark: Bool, reduceBlur: Bool, maxWidth: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let rimColor = dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
        Button {
            guard let albumId = song.albumId, !albumId.isEmpty else { return }
            dismissOverlay()
            router.nowPlaying.close()
            router.open(
                .album(
                    browseId: albumId,
                    seed: BrowseItem(
                        browseId: albumId,
                        title: song.albumName ?? song.title,
                        subtitle: song.artist,
                        thumbnailUrl: song.thumbnailUrl,
                        type: .album
                    )
                )
            )
        } label: {
            HStack(spacing: 12) {
                ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: 10)
                    .trackThumbnailFrame(isVideo: song.isVideo, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    ExplicitSongTitle(song: song, font: CollectionsType.title, color: .primary)
                    if !song.artist.isEmpty {
                        Text(song.artist)
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .frame(width: maxWidth, alignment: .leading)
            .background { FrostedMenuSurface(shape: shape, dark: dark, reduceBlur: reduceBlur) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(rimColor, lineWidth: 0.65))
        }
        .buttonStyle(.plain)
        .compositingGroup()
        .shadow(color: .black.opacity(dark ? 0.44 : 0.18), radius: 22, y: 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(song.title)
    }

    private func menuPanel(dark: Bool, reduceBlur: Bool, width: CGFloat, maxHeight: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        let rimColor = dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)

        return SongActionsSheet(song: song, embeddedInOverlay: true, onDismiss: dismissOverlay)
            .frame(width: width)
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
            .background { FrostedMenuSurface(shape: shape, dark: dark, reduceBlur: reduceBlur) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(rimColor, lineWidth: 0.65))
            .compositingGroup()
            .shadow(color: .black.opacity(dark ? 0.48 : 0.20), radius: 26, y: 14)
    }

    private func dismissOverlay() {
        if let onDismiss {
            onDismiss()
        } else {
            router.dismissSheet()
        }
    }
}

/// The song menu (ports ui/components/SongActionsMenu.kt, with the callbacks MainActivity.kt wires
/// into it). Can be hosted inside `FrostedSongMenuOverlay` or standalone in tests.
struct SongActionsSheet: View {
    let song: Song
    var embeddedInOverlay: Bool = false
    var onDismiss: (() -> Void)? = nil

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var pickingSleepTimer = false
    @State private var viewingAudioQuality = false
    @State private var viewingSongInfo = false
    @State private var loader = SongActionsLoader()

    private var localAudioURL: URL? {
        loader.localAudioURL(for: song, downloadLibrary: model.downloadLibrary)
    }

    private var resolvedAudioSpecs: DownloadedAudioSpecs? {
        loader.resolvedAudioSpecs(for: song, downloadLibrary: model.downloadLibrary)
    }

    private var audioSourceLabel: String? {
        loader.audioSourceLabel(for: song, downloadLibrary: model.downloadLibrary)
    }

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    /// "Opened from the player": the player is up and this is its track. Only that copy of the menu
    /// carries the player's rows (sleep timer, lyrics offset, versions, the log).
    private var fromPlayer: Bool {
        model.router.nowPlaying.isPresented && player.currentSong?.videoId == song.videoId
    }

    /// A local file or a finished download has no YouTube identity to rate, save, fetch again or
    /// share a link for.
    private var isOffline: Bool { song.localUri != nil || LocalPlaylistStore.isDeviceSong(song) }

    private var albumId: String? { nonEmpty(song.albumId) ?? nonEmpty(loader.links?.albumId) }
    private var artistId: String? { nonEmpty(song.artistId) ?? nonEmpty(loader.links?.artistId) }

    var body: some View {
        let dark = colorScheme == .dark
        let ink: Color = dark ? .white : .black
        let labelInk: Color = dark ? Color.white.opacity(0.65) : Color.black.opacity(0.60)
        let dividerInk: Color = dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)

        ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                if pickingSleepTimer {
                    SleepTimerPicker(accent: ink, divider: dividerInk) {
                        withAnimation(.snappy(duration: 0.24)) { pickingSleepTimer = false }
                    }
                    .padding(.vertical, 4)
                } else if viewingAudioQuality, let specs = resolvedAudioSpecs {
                    AudioQualityPanel(
                        specs: specs,
                        sourceLabel: audioSourceLabel,
                        labelColor: labelInk,
                        valueColor: ink,
                        dividerColor: dividerInk
                    ) {
                        withAnimation(.snappy(duration: 0.24)) { viewingAudioQuality = false }
                    }
                    .padding(.vertical, 4)
                } else if viewingSongInfo {
                    SongInfoPanel(
                        song: song,
                        details: loader.mediaDetails,
                        isLoading: loader.loadingMediaDetails,
                        isOffline: isOffline,
                        audioSpecs: resolvedAudioSpecs,
                        sourceLabel: audioSourceLabel,
                        accent: ink,
                        labelColor: labelInk,
                        valueColor: ink,
                        dividerColor: dividerInk
                    ) {
                        withAnimation(.snappy(duration: 0.24)) { viewingSongInfo = false }
                    }
                    .padding(.vertical, 4)
                } else {
                    rows(ink: ink)
                }
            }
            .padding(.vertical, embeddedInOverlay ? 8 : 10)
        }
        .scrollBounceBehavior(.basedOnSize)
        .task(id: song.videoId) {
            await store.loadSongMenu(song.videoId)
        }
        .task(id: song.videoId) {
            await loader.resolveLinksIfNeeded(for: song, fromPlayer: fromPlayer, isOffline: isOffline, repository: model.repository)
        }
        .task(id: song.videoId) {
            await loader.loadMediaDetailsIfNeeded(for: song, isOffline: isOffline, repository: model.repository)
        }
        .task(id: song.videoId) {
            await loader.refreshCacheStatus(for: song, isOffline: isOffline, audioCache: model.audioCache)
        }
        .task(id: "\(song.videoId)|\(song.localPath ?? "")|\(song.downloadFormat ?? "")") {
            await loader.loadAudioQualityIfAvailable(for: song, downloadLibrary: model.downloadLibrary)
        }
        .onDisappear {
            if case .failed = store.service.downloadState(song.videoId) {
                store.service.dismissDownloadFailure(song.videoId)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.songActions")
        .inAppLayoutDirection()
    }

    @ViewBuilder
    private func rows(ink: Color) -> some View {
        let canRate = store.service.isSignedIn && !isOffline
        let shareURL = (!isOffline && !song.videoId.isEmpty) ? DetailText.shareURL(videoId: song.videoId) : nil
        let hasQuickActions = canRate || shareURL != nil

        let quality = PlayerQualityMenu.row(
            for: song, openedFromPlayer: fromPlayer,
            currentItem: player.currentSong.map {
                PlayerQualityMenu.CurrentItem(mediaId: $0.videoId, playbackURI: player.currentPlaybackURI(for: $0))
            },
            hasUpgradeSources: PlayerQuality.hasUpgradeSources(app: model)
        )
        let offersVersion = fromPlayer && !player.isInParty && !isOffline
        let hasVersionGroup = quality != nil || offersVersion
        let canAdd = canRate || LocalPlaylistStore.isDeviceSong(song)
        let hasAccountGroup = canAdd || editablePlaylist != nil

        if hasQuickActions {
            quickActionsHeader(canRate: canRate, shareURL: shareURL)
        }

        if hasVersionGroup {
            if hasQuickActions { FrostedMenuGroupDivider() }
            versionRows(quality: quality, offersVersion: offersVersion)
        }

        if hasAccountGroup {
            if hasQuickActions || hasVersionGroup { FrostedMenuGroupDivider() }
            if LocalPlaylistStore.isDeviceSong(song) { DeviceLikeRow(song: song) }
            if canAdd {
                FrostedMenuRow(symbol: AppSymbol.playlistAdd, label: L10n.addToPlaylist, identifier: "songActions.addToPlaylist") {
                    model.router.present(.playlistPicker([song]))
                }
            }
            if !model.router.nowPlaying.isPresented, model.router.path(for: model.router.selectedTab).last == .history,
               store.canRemoveFromHistory(song) {
                FrostedMenuRow(symbol: "trash", label: L10n.removeFromHistory, tint: .red, identifier: "songActions.removeFromHistory") {
                    close()
                    store.removeFromHistory(song)
                }
            }
            if let editable = editablePlaylist {
                FrostedMenuRow(symbol: "text.badge.minus", label: L10n.removeFromPlaylist, identifier: "songActions.removeFromPlaylist") {
                    close()
                    Task { await store.removeFromPlaylist(editable.browseId, song: song) }
                }
            }
        }

        if hasQuickActions || hasVersionGroup || hasAccountGroup {
            FrostedMenuGroupDivider()
        }
        FrostedMenuRow(symbol: AppSymbol.radio, label: L10n.startRadio, identifier: "songActions.radio") {
            close()
            Task { await player.startRadio(from: song) }
        }
        FrostedMenuRow(symbol: AppSymbol.playNext, label: L10n.playNext, identifier: "songActions.playNext") {
            close()
            player.playNext([song])
        }
        FrostedMenuRow(symbol: AppSymbol.addToQueue, label: L10n.addToQueue, identifier: "songActions.addToQueue") {
            close()
            player.addToQueue([song])
        }
        SongDownloadRow(song: song, isOffline: isOffline, accent: ink)
        if loader.inCache {
            FrostedMenuRow(symbol: "trash", label: "Remove from cache", identifier: "songActions.removeFromCache") {
                close()
                Task { await loader.removeFromCache(song: song, audioCache: model.audioCache, player: player) }
            }
        }
        if let specs = resolvedAudioSpecs {
            FrostedMenuRow(
                symbol: specs.tier.symbol,
                label: "Audio Quality",
                value: specs.shortBadge ?? specs.tier.shortLabel,
                identifier: "songActions.audioQuality"
            ) {
                withAnimation(.snappy(duration: 0.24)) { viewingAudioQuality = true }
            }
        }

        FrostedMenuGroupDivider()
        if let albumId {
            FrostedMenuRow(
                symbol: AppSymbol.album,
                label: L10n.openAlbum,
                subtitle: nonEmpty(song.albumName),
                identifier: "songActions.openAlbum"
            ) {
                openPage(.album(
                    browseId: albumId,
                    seed: BrowseItem(browseId: albumId, title: song.albumName ?? song.title,
                                     subtitle: song.artist, thumbnailUrl: song.thumbnailUrl, type: .album)
                ))
            }
        } else if loader.resolvingLinks {
            FrostedMenuLoadingRow(symbol: AppSymbol.album, label: L10n.openAlbum)
        }
        if let artistId {
            FrostedMenuRow(
                symbol: AppSymbol.artist,
                label: L10n.openArtist,
                subtitle: nonEmpty(song.artist),
                identifier: "songActions.openArtist"
            ) {
                openPage(.artist(
                    browseId: artistId,
                    seed: BrowseItem(browseId: artistId, title: song.artist, subtitle: L10n.artist,
                                     thumbnailUrl: nil, type: .artist)
                ))
            }
        } else if loader.resolvingLinks {
            FrostedMenuLoadingRow(symbol: AppSymbol.artist, label: L10n.openArtist)
        }
        FrostedMenuRow(
            symbol: "info.circle",
            label: "Song Info & Credits",
            value: loader.mediaDetails?.year,
            identifier: "songActions.songInfo"
        ) {
            withAnimation(.snappy(duration: 0.24)) { viewingSongInfo = true }
        }

        if fromPlayer {
            FrostedMenuGroupDivider()
            SleepTimerMenuRow {
                withAnimation(.snappy(duration: 0.24)) { pickingSleepTimer = true }
            }
            FrostedMenuRow(symbol: "slider.horizontal.3", label: L10n.lyricsOffset, identifier: "songActions.lyricsOffset") {
                model.router.present(.lyricsOffset)
            }
            FrostedMenuRow(symbol: "ladybug", label: L10n.copyLog, identifier: "songActions.copyLog") {
                SongMenuActions.copyLog(song: song, player: player)
                close()
            }
        }
    }

    private func quickActionsHeader(canRate: Bool, shareURL: URL?) -> some View {
        let status = player.likeStatus(of: song)
        let liked = status == .like
        let disliked = status == .dislike

        return HStack(spacing: 4) {
            if canRate {
                Button {
                    SongMenuActions.toggleLike(song: song, player: player, store: store)
                } label: {
                    FrostedMenuQuickTile(
                        symbol: liked ? "star.fill" : "star",
                        label: L10n.like,
                        highlighted: liked
                    )
                }
                .buttonStyle(FrostedMenuTileButtonStyle())
                .accessibilityLabel(liked ? L10n.removeFromLiked : L10n.like)
                .accessibilityIdentifier("songActions.like")

                Button {
                    SongMenuActions.toggleDislike(song: song, player: player, store: store)
                } label: {
                    FrostedMenuQuickTile(
                        symbol: disliked ? "heart.slash.fill" : "heart.slash",
                        label: L10n.dislike,
                        highlighted: disliked
                    )
                }
                .buttonStyle(FrostedMenuTileButtonStyle())
                .accessibilityLabel(disliked ? L10n.undoDislike : L10n.dislike)
                .accessibilityIdentifier("songActions.dislike")
            }

            if let shareURL {
                ShareLink(item: shareURL, subject: Text(song.title)) {
                    FrostedMenuQuickTile(symbol: AppSymbol.share, label: L10n.share, highlighted: false)
                }
                .buttonStyle(FrostedMenuTileButtonStyle())
                .accessibilityIdentifier("songActions.share")
            }
        }
        .frame(height: 64)
        .padding(.horizontal, 10)
    }

    @ViewBuilder
    private func versionRows(quality: PlayerQualityMenu.Row?, offersVersion: Bool) -> some View {
        switch quality {
        case .revertToOriginal:
            FrostedMenuRow(symbol: "arrow.uturn.backward", label: L10n.revertToOriginal) {
                player.revertToOriginal()
                close()
            }
        case .upgradeQuality(let enabled):
            FrostedMenuRow(symbol: "sparkles", label: L10n.upgradeQuality, enabled: enabled) {
                player.upgradeQuality()
                close()
            }
        case nil:
            EmptyView()
        }
        if offersVersion {
            FrostedMenuRow(
                symbol: song.isVideo ? AppSymbol.musicNote : "video",
                label: song.isVideo ? L10n.convertToAudio : L10n.convertToVideo
            ) {
                close()
                Task { await player.switchVersion() }
            }
        }
    }

    /// "Remove from this playlist": only on a playlist page the account can edit, for a row that
    /// carries the per-entry id a removal is expressed in, and never from the player.
    private var editablePlaylist: UserPlaylist? {
        guard !fromPlayer, song.setVideoId != nil else { return nil }
        guard let top = model.router.path(for: model.router.selectedTab).last, case .playlist(let browseId, _) = top else { return nil }
        return store.editablePlaylist(browseId)
    }

    private func close() {
        if let onDismiss {
            onDismiss()
        } else {
            model.router.dismissSheet()
            dismiss()
        }
    }

    /// Navigating takes the player down with the sheet, or the page lands behind a still-covering player.
    private func openPage(_ route: AppRoute) {
        close()
        model.router.nowPlaying.close()
        model.router.open(route)
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

/// Shared loader for song metadata, album/artist link resolution, download audio specs, and cache status.
@MainActor
@Observable
final class SongActionsLoader {
    var audioSpecs: DownloadedAudioSpecs?
    var mediaDetails: MediaDetails?
    var loadingMediaDetails = false
    var links: Song?
    var resolvingLinks = false
    var inCache = false

    func localAudioURL(for song: Song, downloadLibrary: DownloadLibrary) -> URL? {
        PlaybackSourceFactory.inspectableAudioURL(for: song, savedURL: downloadLibrary.savedFileURL(for: song.videoId))
    }

    func hasAudioQualityInfo(for song: Song, downloadLibrary: DownloadLibrary) -> Bool {
        localAudioURL(for: song, downloadLibrary: downloadLibrary) != nil
            || !(song.downloadFormat ?? "").isEmpty
            || song.localUri != nil
            || downloadLibrary.records[song.videoId] != nil
    }

    func resolvedAudioSpecs(for song: Song, downloadLibrary: DownloadLibrary) -> DownloadedAudioSpecs? {
        if let audioSpecs { return audioSpecs }
        guard hasAudioQualityInfo(for: song, downloadLibrary: downloadLibrary) else { return nil }
        return DownloadedAudioSpecs.fallback(for: song, fileURL: localAudioURL(for: song, downloadLibrary: downloadLibrary))
    }

    func audioSourceLabel(for song: Song, downloadLibrary: DownloadLibrary) -> String? {
        if let record = downloadLibrary.records[song.videoId] {
            return record.origin == .download ? "BitChord Download" : "Local Import"
        }
        if song.localPath != nil || song.localUri != nil {
            return "Local File"
        }
        return nil
    }

    func loadAudioQualityIfAvailable(for song: Song, downloadLibrary: DownloadLibrary) async {
        do {
            try Task.checkCancellation()
            guard hasAudioQualityInfo(for: song, downloadLibrary: downloadLibrary) else {
                audioSpecs = nil
                return
            }
            let inspected = await DownloadedAudioInspector.shared.inspect(song, fileURL: localAudioURL(for: song, downloadLibrary: downloadLibrary))
            guard !Task.isCancelled else { return }
            audioSpecs = inspected
        } catch is CancellationError {
            return
        } catch {
            songMenuQualityLog.error("Failed inspecting song menu quality for \(song.videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    func resolveLinksIfNeeded(for song: Song, fromPlayer: Bool, isOffline: Bool, repository: YTMusicRepository) async {
        guard fromPlayer, !isOffline, song.albumId == nil || song.artistId == nil else { return }
        resolvingLinks = true
        defer { resolvingLinks = false }
        do {
            try Task.checkCancellation()
            let resolved = try await repository.trackLinks(videoId: song.videoId)
            guard !Task.isCancelled else { return }
            links = resolved
        } catch is CancellationError {
            return
        } catch {
            songMenuQualityLog.error("Failed resolving links for \(song.videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    func loadMediaDetailsIfNeeded(for song: Song, isOffline: Bool, repository: YTMusicRepository) async {
        guard !isOffline, !song.videoId.isEmpty else { return }
        loadingMediaDetails = true
        defer { loadingMediaDetails = false }
        do {
            try Task.checkCancellation()
            let fetched = await repository.mediaInfo(videoId: song.videoId)
            guard !Task.isCancelled else { return }
            mediaDetails = fetched
        } catch is CancellationError {
            return
        } catch {
            songMenuQualityLog.error("Failed loading song info for \(song.videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    func refreshCacheStatus(for song: Song, isOffline: Bool, audioCache: AudioStreamCache?) async {
        guard !isOffline, let audioCache, let trackID = OfflineBackup.trackID(of: song) else {
            inCache = false
            return
        }
        do {
            try Task.checkCancellation()
            let renditions = await audioCache.renditions(ofTrack: trackID)
            guard !Task.isCancelled else { return }
            inCache = !renditions.isEmpty
        } catch is CancellationError {
            return
        } catch {
            songMenuQualityLog.error("Failed checking cache status for \(song.videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    func removeFromCache(song: Song, audioCache: AudioStreamCache?, player: PlayerController) async {
        guard let audioCache, let trackID = OfflineBackup.trackID(of: song) else { return }
        do {
            try Task.checkCancellation()
            await audioCache.discard(trackID: trackID, keepComplete: false)
            inCache = false
            player.notice = QueueNotice(message: "Removed from cache", symbol: "trash")
        } catch is CancellationError {
            return
        } catch {
            songMenuQualityLog.error("Failed removing \(song.videoId, privacy: .public) from cache: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Shared callbacks and formatters reused by both `SongActionsSheet` and `PlayerSongMenuOverlay`.
@MainActor
enum SongMenuActions {
    static func sleepTimerStatus(player: PlayerController) -> String? {
        guard let timer = player.sleepTimer else { return nil }
        if timer.afterTrack { return L10n.afterThisSong }
        guard let remaining = player.sleepTimerRemaining else { return nil }
        let seconds = Int(remaining.rounded(.up))
        if seconds >= 3_600 {
            return String(format: "%d:%02d:%02d", seconds / 3_600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static func toggleLike(song: Song, player: PlayerController, store: CollectionsStore) {
        let status = player.likeStatus(of: song)
        Haptics.shared.play(status == .like ? .toggleOff : .toggleOn)
        let next = player.toggleLike(song)
        Task { await store.ratingChanged(song.videoId, from: status, to: next) }
    }

    static func toggleDislike(song: Song, player: PlayerController, store: CollectionsStore) {
        let status = player.likeStatus(of: song)
        Haptics.shared.play(status == .dislike ? .toggleOff : .toggleOn)
        let next = player.toggleDislike(song)
        Task { await store.ratingChanged(song.videoId, from: status, to: next) }
    }

    static func copyLog(song: Song, player: PlayerController) {
        let text = TrackLog.shared.forTrack(song)
        UIPasteboard.general.string = text
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
        player.notice = QueueNotice(message: L10n.logCopiedLineCount(lines), symbol: nil)
    }
}

/// A local file has a heart and no account rating or dislike action.
struct DeviceLikeRow: View {
    let song: Song
    @Environment(PlayerController.self) private var player

    var body: some View {
        let liked = player.likeStatus(of: song) == .like
        FrostedMenuRow(symbol: liked ? AppSymbol.heartFilled : AppSymbol.heart,
                       label: liked ? L10n.removeFromLiked : L10n.like,
                       identifier: "songActions.like") {
            Haptics.shared.play(liked ? .toggleOff : .toggleOn)
            player.toggleLike(song)
        }
    }
}

/// Uniform download row model shared between list song overlay and floating player menu.
struct SongDownloadRowState {
    let symbol: String
    let label: String
    let value: String?
    let tint: Color?
    let accent: Color
    var isSaved = false
    var isFailed = false
    let action: () -> Void

    @MainActor
    static func resolve(song: Song, isOffline: Bool, accent: Color, store: CollectionsStore,
                        download: @escaping () -> Void) -> SongDownloadRowState? {
        let service = store.service
        switch service.downloadState(song.videoId) {
        case .queued:
            return SongDownloadRowState(
                symbol: "arrow.down.circle.dotted",
                label: DownloadNotice.queuedRowLabel(waitingForWiFi: service.isWaitingForWiFi),
                value: L10n.cancel,
                tint: nil,
                accent: accent,
                action: { service.cancelDownload(song.videoId) }
            )
        case .running(let fraction):
            return SongDownloadRowState(
                symbol: "arrow.down.circle.dotted",
                label: L10n.downloadNotificationTitle,
                value: fraction > 0 ? "\(Int(fraction * 100))%" : nil,
                tint: accent,
                accent: accent,
                action: { service.cancelDownload(song.videoId) }
            )
        case .failed(let reason):
            return SongDownloadRowState(
                symbol: "exclamationmark.circle",
                label: reason,
                value: L10n.retry,
                tint: .red,
                accent: .red,
                isFailed: true,
                action: {
                    if !service.retryDownload(song.videoId) { download() }
                }
            )
        case nil:
            if service.isDownloaded(song.videoId) {
                return SongDownloadRowState(
                    symbol: AppSymbol.downloaded,
                    label: L10n.savedToDownloads,
                    value: L10n.delete,
                    tint: accent,
                    accent: accent,
                    isSaved: true,
                    action: { service.deleteDownload(song.videoId) }
                )
            } else if !isOffline {
                return SongDownloadRowState(
                    symbol: AppSymbol.download,
                    label: L10n.download,
                    value: nil,
                    tint: nil,
                    accent: accent,
                    action: download
                )
            } else {
                return nil
            }
        }
    }
}

/// One row carrying the whole life of a download (SongActionsSheet.kt's DownloadRow).
struct SongDownloadRow: View {
    let song: Song
    let isOffline: Bool
    let accent: Color

    @Environment(AppModel.self) private var model
    @State private var document: DownloadedAudioDocument?
    @State private var exporting = false
    @State private var confirmingImportDeletion = false
    @State private var exportError: String?

    private var downloadAction: () -> Void {
        if case .songActions(let selected, true) = model.router.sheet, selected.videoId == song.videoId {
            return { _ = model.downloads.download([song], preferCache: true) }
        }
        return { CollectionsStore.shared(for: model).download(song) }
    }

    var body: some View {
        let store = CollectionsStore.shared(for: model)
        VStack(spacing: 0) {
            // Imports share the saved-file index with downloads, but belong to Local Music.
            if model.downloadLibrary.records[song.videoId]?.origin == .imported {
                FrostedMenuRow(symbol: "folder", label: L10n.importedMusic, value: L10n.delete,
                               identifier: "songActions.deleteImport") {
                    confirmingImportDeletion = true
                }
                .confirmationDialog(song.title, isPresented: $confirmingImportDeletion, titleVisibility: .visible) {
                    Button(L10n.delete, role: .destructive) {
                        store.service.deleteDownload(song.videoId)
                    }
                    Button(L10n.cancel, role: .cancel) {}
                } message: {
                    Text(L10n.importedMusic)
                }
            } else if let row = SongDownloadRowState.resolve(song: song, isOffline: isOffline, accent: accent,
                                                            store: store, download: downloadAction) {
                FrostedMenuRow(
                    symbol: row.symbol,
                    label: row.label,
                    labelLines: row.isFailed ? nil : 2,
                    value: row.value,
                    tint: row.tint,
                    valueColor: row.accent,
                    identifier: "songActions.download",
                    action: row.action
                )
                if row.isSaved, model.downloadLibrary.records[song.videoId]?.origin == .download {
                    FrostedMenuRow(symbol: "square.and.arrow.up", label: L10n.exportToFiles,
                                   identifier: "songActions.exportToFiles", action: exportSong)
                }
            }
        }
        .fileExporter(isPresented: $exporting, document: document,
                      contentTypes: document.map { [$0.type] } ?? [],
                      defaultFilename: document?.filename) { result in
            document = nil
            if case .failure(let error) = result { report(error) }
        } onCancellation: {
            document = nil
        }
        .alert(L10n.exportToFiles, isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button(L10n.done, role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }

    private func exportSong() {
        let library = model.downloadLibrary
        do {
            guard let record = library.records[song.videoId], record.path == library.saved[song.videoId] else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            let audio = try library.store.exportAudio(record)
            document = DownloadedAudioDocument(song: song, url: audio.url, type: audio.type)
            exporting = true
        } catch {
            report(error)
        }
    }

    private func report(_ error: Error) {
        guard !(error is CancellationError), (error as? CocoaError)?.code != .userCancelled else { return }
        DebugLog.w("Downloads", "Audio export failed (\((error as NSError).code))")
        exportError = L10n.exportFailed(error.localizedDescription)
    }
}

/// Gives Files the original tagged audio without decoding it or loading the track into view state.
private struct DownloadedAudioDocument: FileDocument {
    static let readableContentTypes: [UTType] = []
    static let writableContentTypes: [UTType] = [.audio]

    let url: URL
    let type: UTType
    let filename: String

    init(song: Song, url: URL, type: UTType) {
        self.url = url
        self.type = type
        filename = DownloadStore.fileName(for: song, extension: url.pathExtension)
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.featureUnsupported)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: url, options: [])
    }
}

/// Keep the countdown current in both song menus even after the picker closes.
struct SleepTimerMenuRow: View {
    let action: () -> Void
    @Environment(PlayerController.self) private var player

    var body: some View {
        if player.sleepTimer?.deadline != nil {
            TimelineView(.periodic(from: .now, by: 1)) { _ in row }
        } else {
            row
        }
    }

    private var row: some View {
        FrostedMenuRow(
            symbol: AppSymbol.sleepTimer,
            label: L10n.sleepTimer,
            value: SongMenuActions.sleepTimerStatus(player: player),
            identifier: "songActions.sleepTimer",
            action: action
        )
    }
}

/// End of track, presets and custom durations share the same countdown and fade preference.
struct SleepTimerPicker: View {
    let accent: Color
    let divider: Color
    let onBack: () -> Void

    @Environment(PlayerController.self) private var player
    @State private var pickingCustom = false
    @State private var minutes = 90
    private static let step = 5
    private static let range = step...720

    var body: some View {
        VStack(spacing: 0) {
            if pickingCustom {
                customPicker
            } else {
                timerOptions
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.sleepTimer")
    }

    @ViewBuilder
    private var timerOptions: some View {
        @Bindable var settings = player.settings
        let timer = player.sleepTimer
        let custom = timer?.presetMinutes.flatMap { SleepTimerRequest.presetMinutes.contains($0) ? nil : $0 }
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            SheetPanelHeader(title: L10n.sleepTimer, subtitle: subtitle(timer), onBack: onBack)
        }
        SheetDivider(color: divider)
        option(L10n.afterThisSong, selected: timer?.afterTrack == true) {
            player.startSleepTimerAfterTrack()
        }
        ForEach(SleepTimerRequest.presetMinutes, id: \.self) { preset in
            presetOption(preset, timer: timer)
        }
        Button {
            minutes = custom ?? 90
            withAnimation(.snappy(duration: 0.24)) { pickingCustom = true }
        } label: {
            HStack {
                Text(L10n.sleepTimerCustom)
                Spacer()
                if let custom {
                    Text(durationLabel(custom)).monospacedDigit()
                    Image(systemName: AppSymbol.check).accessibilityLabel(L10n.running)
                } else {
                    Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                }
            }
            .font(CollectionsType.body)
            .padding(.horizontal, 22)
            .padding(.vertical, 15)
            .contentShape(Rectangle())
        }
        .buttonStyle(SheetRowButtonStyle())
        .accessibilityAddTraits(custom == nil ? [] : .isSelected)
        .accessibilityIdentifier("sleepTimer.custom")
        SheetDivider(color: divider)
        Toggle(L10n.sleepTimerFadeOut, isOn: $settings.sleepTimerFadeOut)
            .tint(AppTheme.switchTint)
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .accessibilityIdentifier("sleepTimer.fadeOut")
        if timer != nil {
            SheetActionRow(symbol: AppSymbol.close, label: L10n.turnOffTimer, accent: accent, identifier: "sleepTimer.off") {
                player.cancelSleepTimer()
                onBack()
            }
        }
    }

    @ViewBuilder
    private var customPicker: some View {
        SheetPanelHeader(title: L10n.sleepTimerCustom, subtitle: L10n.sleepTimer) {
            withAnimation(.snappy(duration: 0.24)) { pickingCustom = false }
        }
        SheetDivider(color: divider)
        VStack(spacing: 12) {
            HStack(spacing: 4) {
                adjustButton(-Self.step)
                Text(durationLabel(minutes))
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                adjustButton(Self.step)
            }
            Slider(value: Binding(get: { Double(minutes) }, set: { minutes = Int($0.rounded()) }),
                   in: Double(Self.range.lowerBound)...Double(Self.range.upperBound), step: Double(Self.step)) {
                Text(L10n.minutes)
            }
            .tint(accent)
            .accessibilityValue(durationLabel(minutes))
            .accessibilityIdentifier("sleepTimer.minutes")
            Button {
                Haptics.shared.play(.select)
                player.startSleepTimer(minutes: minutes)
                onBack()
            } label: {
                Text(L10n.startSleepTimer)
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .background(accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sleepTimer.start")
        }
        .padding(18)
    }

    private func adjustButton(_ delta: Int) -> some View {
        Button {
            minutes += delta
        } label: {
            Image(systemName: delta < 0 ? "minus" : "plus")
                .frame(width: 44, height: 44)
                .background(.primary.opacity(0.1), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!Self.range.contains(minutes + delta))
        .accessibilityLabel((delta < 0 ? "−" : "+") + L10n.minuteCount(Self.step))
    }

    private func durationLabel(_ minutes: Int) -> String {
        if minutes < 60 { return L10n.minuteCount(minutes) }
        if minutes == 60 { return L10n.oneHour }
        if minutes.isMultiple(of: 60) { return L10n.hourCount(minutes / 60) }
        return L10n.hoursMinutesShort(minutes / 60, minutes % 60)
    }

    private func subtitle(_ timer: SleepTimerState?) -> String {
        if timer?.afterTrack == true { return L10n.pauseAfterSong }
        guard let countdown = SongMenuActions.sleepTimerStatus(player: player) else { return L10n.pauseAfterAWhile }
        return L10n.pauseCountdown(countdown)
    }

    private func presetOption(_ minutes: Int, timer: SleepTimerState?) -> some View {
        let label: String = minutes == 60 ? L10n.oneHour : L10n.minuteCount(minutes)
        let selected: Bool = timer?.presetMinutes == minutes && timer?.afterTrack != true
        return option(label, selected: selected) { player.startSleepTimer(minutes: minutes) }
    }

    private func option(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.shared.play(.select)
            action()
            onBack()
        } label: {
            HStack {
                Text(label).font(CollectionsType.body)
                Spacer()
                if selected {
                    Image(systemName: AppSymbol.check)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(accent)
                        .accessibilityLabel(L10n.running)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 15)
            .contentShape(Rectangle())
        }
        .buttonStyle(SheetRowButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
