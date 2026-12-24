import BitChordCore
import SwiftUI
import Theming

// Ports the scaffold of MainActivity.kt: four tabs (FloatingBottomBar), each with its own page
// stack, the mini player riding above the tab bar, the queue-action toast, sheets over everything,
// and Now Playing rising from the mini player.

/// The app's tab shell.
struct RootTabView: View {
    var glass = GlassAppearance()
    @Environment(AppRouter.self) private var router
    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(LikeState.self) private var likeState
    @Environment(SearchHistory.self) private var searchHistory
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var searchAfterPlayer = false
    @State private var downloadsReady = false
    @State private var activeBrowseItem: BrowseItem?
    @State private var activeBrowseAnchor: CGRect?
    @State private var activeBrowseSnapshot: UIImage?
    @State private var browseOverlayExpanded = false
    @State private var browseDismissTask: Task<Void, Never>?
    @State private var activeProfileOverlay = false
    @State private var activeProfileSnapshot: OverlayBackdropRenderer.CapturedBackdrop?
    @State private var profileOverlayExpanded = false
    @State private var profileDismissTask: Task<Void, Never>?
    @State private var activeSongItem: Song?
    @State private var activeSongAnchor: CGRect?
    @State private var activeSongShowsPreview = true
    @State private var activeSongSnapshot: OverlayBackdropRenderer.CapturedBackdrop?
    @State private var songOverlayExpanded = false
    @State private var songDismissTask: Task<Void, Never>?

    var body: some View {
        @Bindable var router = router
        tabShell
        .modifier(PlayerShortcuts(
            enabled: !router.nowPlaying.isPresented && router.sheet == nil &&
                activeBrowseItem == nil && activeSongItem == nil && !activeProfileOverlay,
            search: { router.select(.search) },
            lyrics: {
                settings.lastPlayerScreen = .lyrics
                router.nowPlaying.open()
            },
            escape: router.selectedTab == .search && router.path(for: .search).isEmpty
                ? { router.leaveSearch() } : nil
        ))
        .overlay(alignment: .bottom) {
            if #available(iOS 26.1, *), !router.nowPlaying.isPresented {
                VStack(spacing: 8) {
                    UpdateToastOverlay(
                        bottomPadding: 0,
                        onRemindLater: { remindMeLater() },
                        onInstall: { openUpdaterFromToast() }
                    )
                    QueueNoticeOverlay(bottomPadding: 0)
                }
                .padding(.bottom, player.currentSong != nil ? 132 : 82)
            }
        }
        .overlay {
            if let activeBrowseItem {
                FrostedBrowseMenuOverlay(
                    item: activeBrowseItem,
                    sourceFrame: activeBrowseAnchor,
                    backdropSnapshot: activeBrowseSnapshot,
                    isExpanded: browseOverlayExpanded,
                    onDismiss: { router.dismissSheet() }
                )
                .allowsHitTesting(browseOverlayExpanded)
            }
        }
        .overlay {
            if let activeSongItem {
                FrostedSongMenuOverlay(
                    song: activeSongItem,
                    sourceFrame: activeSongAnchor,
                    showsPreviewCard: activeSongShowsPreview,
                    backdrop: activeSongSnapshot,
                    isExpanded: songOverlayExpanded,
                    onDismiss: { router.dismissSheet() }
                )
                .allowsHitTesting(songOverlayExpanded)
            }
        }
        .overlay {
            if activeProfileOverlay {
                FrostedProfileSwitcherOverlay(
                    backdrop: activeProfileSnapshot,
                    isExpanded: profileOverlayExpanded,
                    onDismiss: { router.dismissSheet() }
                )
                .allowsHitTesting(profileOverlayExpanded)
            }
        }
        .onChange(of: requestedBrowseItem, initial: true) { _, next in
            syncBrowseOverlay(for: next)
        }
        .onChange(of: requestedSongItem, initial: true) { _, next in
            syncSongOverlay(for: next)
        }
        .onChange(of: requestedProfileSwitcher, initial: true) { _, next in
            syncProfileOverlay(for: next)
        }
        .sheet(item: modalSheetBinding) { sheet in
            presented(SheetDestination(sheet: sheet))
        }
        .fullScreenCover(isPresented: router.nowPlaying.presentation, onDismiss: {
            // Search can only take keyboard focus once the player releases the window.
            guard searchAfterPlayer else { return }
            searchAfterPlayer = false
            router.select(.search)
        }) {
            // Not themed: the player is always dark, and a forced Light theme from here would
            // compete with its own `.preferredColorScheme(.dark)`.
            presented(NowPlayingScreen(onSearch: {
                searchAfterPlayer = true
                router.nowPlaying.close()
            }), themed: false)
                // The tabs stay drawn under the player, so pulling it down shows them.
                .presentationBackground(.clear)
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom }) {
            router.nowPlaying.travel = $0
        }
        .onChange(of: player.currentSong == nil) { _, nothingLoaded in
            // The queue was cleared under an open player.
            if nothingLoaded { router.nowPlaying.close() }
        }
        .environment(\.downloadsReady, downloadsReady)
        // The account menu's answer for the identity requests act as (MainViewModel's
        // `loadAccount` after every identity change): the top bar's photo and the account card.
        .task(id: model.accounts.listenerKey) {
            guard model.accounts.isSignedIn, model.accounts.account == nil else { return }
            await model.accounts.refreshAccount()
        }
        .task {
            // AppModel opens the download manager a moment after launch, off the first frame; the
            // top bar's batch indicator reads it only after that.
            try? await Task.sleep(for: .seconds(2.5))
            downloadsReady = true
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-previewUpdateToast") {
                AppUpdateService.shared.showLaunchToastIfNeeded(for: "1.3.5")
                return
            }
            #endif
            let net = model.network.status
            if net.isOnline {
                Task { await DriveBackupManager.shared.syncIfDue(in: model) }
                if UserDefaults.standard.bool(forKey: OnboardingScreen.doneKey) {
                    await AppUpdateService.shared.checkOnLaunch()
                }
            }
        }
        #if DEBUG
        .task { await openAccountDebugTarget() }
        .dockProbe()
        #endif
    }

    private func remindMeLater() {
        Haptics.shared.play(.tap)
        AppUpdateService.shared.remindMeLater()
    }

    private func openUpdaterFromToast() {
        Haptics.shared.play(.select)
        AppUpdateService.shared.dismissToast()
        router.openUpdater()
    }

    private var requestedBrowseItem: BrowseItem? {
        guard !router.nowPlaying.isPresented, case .browseActions(let item) = router.sheet else { return nil }
        return item
    }

    private var requestedSongItem: Song? {
        guard !router.nowPlaying.isPresented, case .songActions(let song, _) = router.sheet else { return nil }
        return song
    }

    private var requestedProfileSwitcher: Bool {
        guard !router.nowPlaying.isPresented, case .profileSwitcher = router.sheet else { return false }
        return true
    }

    private func syncBrowseOverlay(for next: BrowseItem?) {
        let reduceMotion = settings.reduceAnimation || systemReduceMotion
        if let next {
            browseDismissTask?.cancel()
            browseDismissTask = nil
            let dark = settings.themeMode.colorScheme.map { $0 == .dark } ?? (systemColorScheme == .dark)
            if activeBrowseItem == nil && !glass.solid {
                activeBrowseSnapshot = OverlayBackdropRenderer.captureBlurredBackdrop(dark: dark)
            }
            activeBrowseAnchor = router.menuSourceFrame
            activeBrowseItem = next
            browseOverlayExpanded = false
            DispatchQueue.main.async {
                guard activeBrowseItem == next else { return }
                withAnimation(reduceMotion ? .linear(duration: 0.14) : .spring(response: 0.36, dampingFraction: 0.65)) {
                    browseOverlayExpanded = true
                }
            }
            return
        }

        guard activeBrowseItem != nil else { return }
        if router.sheet != nil || router.nowPlaying.isPresented {
            browseDismissTask?.cancel()
            browseDismissTask = nil
            browseOverlayExpanded = false
            activeBrowseItem = nil
            activeBrowseAnchor = nil
            activeBrowseSnapshot = nil
            return
        }
        withAnimation(.easeOut(duration: reduceMotion ? 0.11 : 0.22)) {
            browseOverlayExpanded = false
        }
        browseDismissTask?.cancel()
        browseDismissTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(reduceMotion ? 115 : 230))
            } catch {
                return
            }
            guard !Task.isCancelled, requestedBrowseItem == nil else { return }
            activeBrowseItem = nil
            activeBrowseAnchor = nil
            activeBrowseSnapshot = nil
            browseDismissTask = nil
        }
    }

    private func syncSongOverlay(for next: Song?) {
        let reduceMotion = settings.reduceAnimation || systemReduceMotion
        if let next {
            songDismissTask?.cancel()
            songDismissTask = nil
            let dark = settings.themeMode.colorScheme.map { $0 == .dark } ?? (systemColorScheme == .dark)
            if activeSongItem == nil && !glass.solid {
                activeSongSnapshot = OverlayBackdropRenderer.captureBlurred(
                    dark: dark,
                    blurRadius: 11.0,
                    saturation: dark ? 1.30 : 1.15
                )
            }
            activeSongAnchor = router.menuSourceFrame
            activeSongShowsPreview = router.menuShowsPreviewCard
            activeSongItem = next
            songOverlayExpanded = false
            DispatchQueue.main.async {
                guard activeSongItem == next else { return }
                let anim: Animation = reduceMotion
                    ? .linear(duration: 0.14)
                    : .spring(response: 0.34, dampingFraction: 0.72)
                withAnimation(anim) { songOverlayExpanded = true }
            }
            return
        }

        guard activeSongItem != nil else { return }
        if router.sheet != nil || router.nowPlaying.isPresented {
            songDismissTask?.cancel()
            songDismissTask = nil
            songOverlayExpanded = false
            activeSongItem = nil
            activeSongAnchor = nil
            activeSongSnapshot = nil
            return
        }
        withAnimation(.easeOut(duration: reduceMotion ? 0.10 : 0.19)) {
            songOverlayExpanded = false
        }
        songDismissTask?.cancel()
        songDismissTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(reduceMotion ? 110 : 200))
            } catch {
                return
            }
            guard !Task.isCancelled, requestedSongItem == nil else { return }
            activeSongItem = nil
            activeSongAnchor = nil
            activeSongSnapshot = nil
            songDismissTask = nil
        }
    }

    private func syncProfileOverlay(for next: Bool) {
        let reduceMotion = settings.reduceAnimation || systemReduceMotion
        if next {
            profileDismissTask?.cancel()
            profileDismissTask = nil
            let dark = settings.themeMode.colorScheme.map { $0 == .dark } ?? (systemColorScheme == .dark)
            if !activeProfileOverlay && !glass.solid {
                activeProfileSnapshot = OverlayBackdropRenderer.captureBlurred(
                    dark: dark,
                    blurRadius: 14.0,
                    saturation: dark ? 1.25 : 1.15
                )
            }
            activeProfileOverlay = true
            profileOverlayExpanded = false
            DispatchQueue.main.async {
                guard activeProfileOverlay else { return }
                withAnimation(reduceMotion ? .linear(duration: 0.14) : .easeOut(duration: 0.22)) {
                    profileOverlayExpanded = true
                }
            }
            return
        }

        guard activeProfileOverlay else { return }
        if router.sheet != nil || router.nowPlaying.isPresented {
            profileDismissTask?.cancel()
            profileDismissTask = nil
            profileOverlayExpanded = false
            activeProfileOverlay = false
            activeProfileSnapshot = nil
            return
        }
        withAnimation(.easeOut(duration: reduceMotion ? 0.10 : 0.18)) {
            profileOverlayExpanded = false
        }
        profileDismissTask?.cancel()
        profileDismissTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(reduceMotion ? 110 : 190))
            } catch {
                return
            }
            guard !Task.isCancelled, !requestedProfileSwitcher else { return }
            activeProfileOverlay = false
            activeProfileSnapshot = nil
            profileDismissTask = nil
        }
    }

    private var modalSheetBinding: Binding<AppSheet?> {
        Binding(
            get: {
                guard !router.nowPlaying.isPresented else { return nil }
                if case .browseActions = router.sheet { return nil }
                if case .songActions = router.sheet { return nil }
                if case .profileSwitcher = router.sheet { return nil }
                return router.sheet
            },
            set: { next in
                router.sheet = next
            }
        )
    }

    /// A sheet or cover hung from the TabView, given the environment this view reads. On a Mac
    /// (Catalyst) such a presentation does not inherit it, and its first view reading `AppModel`
    /// stops the app. Passed on from what is here rather than rebuilt from `AppModel`, so a host
    /// that wires its own player or settings keeps them.
    private func presented<Content: View>(_ content: Content, themed: Bool = true) -> some View {
        content
            .environment(model)
            .environment(router)
            .environment(player)
            .environment(settings)
            .environment(likeState)
            .environment(searchHistory)
            .environment(\.locale, locale)
            .environment(\.layoutDirection, layoutDirection)
            // Light and Dark force the theme on presented screens too (Theme.kt).
            .preferredColorScheme(themed ? settings.themeMode.colorScheme : nil)
    }

    /// Native Liquid Glass tab shell on iOS 26.1+ (scroll-collapsing pill bar, separated circular
    /// Search tab, and system-hosted `MiniPlayer` bottom accessory), falling back cleanly on earlier OS.
    @ViewBuilder
    private var tabShell: some View {
        if #available(iOS 26.1, *) {
            TabView(selection: tabSelection) {
                Tab(value: AppTab.home) {
                    TabStack(tab: .home, hostsLegacyAccessory: false)
                } label: {
                    Label(AppTab.home.title, systemImage: AppTab.home.symbol)
                }
                Tab(value: AppTab.explore) {
                    TabStack(tab: .explore, hostsLegacyAccessory: false)
                } label: {
                    Label(AppTab.explore.title, systemImage: AppTab.explore.symbol)
                }
                Tab(value: AppTab.radio) {
                    TabStack(tab: .radio, hostsLegacyAccessory: false)
                } label: {
                    Label(AppTab.radio.title, systemImage: AppTab.radio.symbol)
                }
                Tab(value: AppTab.library) {
                    TabStack(tab: .library, hostsLegacyAccessory: false)
                } label: {
                    Label(AppTab.library.title, systemImage: AppTab.library.symbol)
                }
                Tab(value: AppTab.search, role: .search) {
                    TabStack(tab: .search, hostsLegacyAccessory: false)
                } label: {
                    Label(AppTab.search.title, systemImage: AppTab.search.symbol)
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
            .tabViewBottomAccessory(isEnabled: player.currentSong != nil) {
                MiniPlayerAccessoryHost(tab: router.selectedTab)
            }
        } else {
            TabView(selection: tabSelection) {
                ForEach(AppTab.allCases) { tab in
                    TabStack(tab: tab, hostsLegacyAccessory: true)
                        .tabItem { Label(tab.title, systemImage: tab.symbol) }
                        .tag(tab)
                }
            }
        }
    }

    #if DEBUG
    /// `-accountOpen …` (AccountDebugLaunch): the account pages open on the Home tab, stacked the
    /// way they are reached (Settings → Account & integrations → Discord).
    private func openAccountDebugTarget() async {
        switch AccountDebugLaunch.target {
        case .account, .listenBrainzToken, .lastfmLogin:
            router.open(.settings)
            router.open(.account)
        case .discord, .discordToken, .discordStatus, .discordLogin:
            router.open(.settings)
            router.open(.account)
            router.open(.discord)
        case .profiles:
            // Give the root tab view a moment to finish its first layout pass so the overlay
            // backdrop captures real screen content instead of a blank frame.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            router.present(.profileSwitcher)
        case .signIn: router.present(.googleSignIn)
        case .library: router.selectedTab = .library
        case .spotify:
            router.selectedTab = .library
            router.open(.spotify)
        case .spotifyImport:
            router.selectedTab = .library
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            router.present(.spotifyImport)
        case nil:
            if let settingsTarget = SettingsDebugLaunch.take() {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                router.open(.settings)
                if let cat = SettingsCategory(rawValue: settingsTarget) {
                    router.open(.settingsCategory(cat))
                }
            } else if let browseTarget = BrowseDebugLaunch.target {
                if ["search", "searchLibrary", "searchAddons", "searchAddonsDemo"].contains(browseTarget) {
                    try? await Task.sleep(for: .milliseconds(600))
                    guard !Task.isCancelled else { return }
                    router.select(.search)
                } else if ["songMenu", "songPopover", "playlistPicker", "newPlaylist"].contains(browseTarget) {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    let sample = BrowseDebugLaunch.sampleRecents[0]
                    if browseTarget == "playlistPicker" {
                        router.present(.playlistPicker([sample]))
                    } else if browseTarget == "newPlaylist" {
                        router.present(.playlistPicker([]))
                    } else if browseTarget == "songPopover" {
                        let screenWidth = UIApplication.shared.connectedScenes
                            .compactMap { ($0 as? UIWindowScene)?.windows.first(where: \.isKeyWindow)?.bounds.width }
                            .first ?? 393
                        let buttonAnchor = CGRect(x: max(20, screenWidth - 56), y: 210, width: 36, height: 44)
                        router.present(.songActions(sample), sourceFrame: buttonAnchor, showsPreviewCard: false)
                    } else {
                        router.present(.songActions(sample), showsPreviewCard: true)
                    }
                }
            } else if DownloadsDemoService.isRequested, !DownloadsDemoService.openTargets.isEmpty {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                router.selectedTab = .library
                router.open(.downloads)
            }
        }
    }
    #endif

    /// Goes through the router so re-selecting a tab pops it to its root and the Search tab
    /// focuses its field.
    private var tabSelection: Binding<AppTab> {
        Binding(
            get: { router.selectedTab },
            set: { tab in
                if tab != router.selectedTab { Haptics.shared.play(.select) }
                router.select(tab)
            }
        )
    }
}

/// One tab: its root screen in a NavigationStack over the router's path for it, running on to the
/// foot of the screen behind the glass bars (with a bottom fade and the inset accessory below iOS 26).
struct TabStack: View {
    let tab: AppTab
    var hostsLegacyAccessory: Bool = false
    @Environment(AppRouter.self) private var router
    @Environment(PlayerController.self) private var player

    var body: some View {
        let path = router.path(for: tab)
        let usesArtworkWash: Bool = switch path.last {
        case .album, .playlist, .artist: true
        default: false
        }

        NavigationStack(path: pathBinding) {
            root
                .appTopBar(TopBarPlacement(tab: tab, route: nil, path: path))
                .navigationDestination(for: AppRoute.self) { route in
                    RouteDestination(route: route)
                        .appTopBar(TopBarPlacement(tab: tab, route: route, path: path))
                }
        }
        .modifier(ClearBottomBar(tab: tab, enabled: !hostsLegacyAccessory))
        .overlay(alignment: .bottom) {
            // Only under the solid tab bar of iOS 17–25. Beneath the glass bars it dimmed the last
            // rows of every page long before they reached the bar, and the owner wants them clear.
            if hostsLegacyAccessory, !usesArtworkWash {
                BottomFadeScrim(withMiniPlayer: player.currentSong != nil)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .modifier(LegacyBottomAccessoryModifier(tab: tab, enabled: hostsLegacyAccessory))
    }

    private var pathBinding: Binding<[AppRoute]> {
        Binding(get: { router.path(for: tab) }, set: { router.setPath($0, for: tab) })
    }

    @ViewBuilder
    private var root: some View {
        switch tab {
        case .home: HomeScreen()
        case .explore: ExploreScreen()
        case .radio: MixesScreen()
        case .library: LibraryScreen()
        case .search: SearchScreen()
        }
    }
}

/// Nothing of the system's behind the floating tab bar and mini player: no tab bar background, and no
/// scroll edge effect along the foot of any page in the tab. iOS draws that effect as a solid band
/// with a hard top edge when Reduce Transparency is on, so covers were cut off in a straight line at
/// the top of the bars. The bars' own glass is iOS's, and stays as the phone's settings have it.
private struct ClearBottomBar: ViewModifier {
    let tab: AppTab
    let enabled: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled, #available(iOS 26.0, *) {
            content
                .toolbarBackground(.hidden, for: .tabBar)
                .scrollEdgeEffectHidden(true, for: .bottom)
                .onChange(of: reduceTransparency, initial: true) { _, solid in
                    guard tab == .home else { return }
                    TrackLog.d("App", "bottom bar: no fade and no band behind it; Reduce Transparency is "
                        + (solid ? "on, so iOS draws the bars solid" : "off, so the bars are glass"), about: nil)
                }
        } else {
            content
        }
    }
}

private struct LegacyBottomAccessoryModifier: ViewModifier {
    let tab: AppTab
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                BottomAccessory(tab: tab)
            }
        } else {
            content
        }
    }
}

/// The queue notice and the mini player, stacked above the tab bar on iOS 17–25.
private struct BottomAccessory: View {
    let tab: AppTab
    @Environment(AppRouter.self) private var router
    @Environment(PlayerController.self) private var player

    private let updater = AppUpdateService.shared

    var body: some View {
        VStack(spacing: 8) {
            UpdateToastOverlay(
                bottomPadding: 0,
                onRemindLater: {
                    Haptics.shared.play(.tap)
                    updater.remindMeLater()
                },
                onInstall: {
                    Haptics.shared.play(.select)
                    updater.dismissToast()
                    router.openUpdater()
                }
            )
            QueueNoticeOverlay(bottomPadding: 0)
            if player.currentSong != nil {
                MiniPlayer(tab: tab)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, player.currentSong == nil && player.notice == nil && updater.activeToastVersion == nil ? 0 : 8)
        .animation(.spring(duration: 0.3), value: updater.activeToastVersion)
        .animation(.spring(duration: 0.3), value: player.notice?.id)
        .animation(.spring(duration: 0.3), value: player.currentSong == nil)
    }
}

/// The screen for a pushed route.
struct RouteDestination: View {
    let route: AppRoute

    var body: some View {
        switch route {
        case .album(let browseId, let seed), .playlist(let browseId, let seed):
            AlbumPlaylistScreen(browseId: browseId, seed: seed)
        case .artist(let browseId, let seed):
            ArtistScreen(browseId: browseId, seed: seed)
        case .moodGenre(let moodGenre):
            MoodGenreScreen(moodGenre: moodGenre)
        case .moodGrid:
            MoodGridScreen()
        case .history:
            HistoryScreen()
        case .offlineBackup:
            OfflineBackupScreen()
        case .folder(let folder):
            DownloadsScreen(folder: folder)
        case .downloadQueue:
            DownloadManagerScreen()
        case .networkLibrary(let kind):
            NetworkLibraryScreen(kind: kind)
        case .settings:
            SettingsScreen()
        case .settingsCategory(let category):
            SettingsScreen(category: category)
        case .checkForUpdates:
            UpdaterScreen()
        case .widgets:
            WidgetsScreen()
        case .equalizer:
            EqualizerScreen()
        case .sources:
            SourcesScreen()
        case .account:
            AccountScreen()
        case .discord:
            DiscordScreen()
        case .listenTogether:
            ListenTogetherScreen()
        case .replay:
            ReplayScreen()
        case .spotify:
            SpotifyLibraryScreen()
        case .libraryShowAll(let browseId, let title):
            LibraryShowAllScreen(browseId: browseId, title: title)
        }
    }
}

/// The view for a sheet.
struct SheetDestination: View {
    let sheet: AppSheet
    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings

    private var artworkWash: Color? {
        PlayerArtworkLoader.url(for: player.currentSong)
            .flatMap { ArtworkPaletteCache.shared.cachedSeed(for: $0) }?
            .palette(dark: true).wash.color
    }

    var body: some View {
        switch sheet {
        case .songActions(let song, _):
            SongActionsSheet(song: song)
        case .browseActions(let item):
            BrowseActionsSheet(item: item)
                .presentationDetents([.medium, .large])
        case .playlistPicker(let songs):
            PlaylistPickerSheet(songs: songs)
                .presentationDetents([.large])
                .presentationDragIndicator(.hidden)
                .presentationBackground(Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .black : .white }))
        case .spotifyImport:
            SpotifyImportSheet()
                .presentationDetents([.large])
                .presentationDragIndicator(.hidden)
                .presentationBackground(Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .black : .white }))
        case .editPlaylist(let playlist, let listener):
            EditPlaylistSheet(playlist: playlist, listener: listener)
                .presentationDetents([.large])
                .presentationDragIndicator(.hidden)
        case .downloadManager:
            DownloadManagerSheet()
        case .lyricsSources:
            LyricsSourcesSheet()
        case .lyricsProvider:
            LyricsProviderSheet()
                .presentationDetents([.medium, .large])
        case .lyricsOffset:
            LyricsOffsetSheet(tintWash: settings.disableBlendEffects ? nil : artworkWash)
        case .translationLanguage:
            TranslationLanguageSheet()
        case .profileSwitcher:
            ProfileSwitcher()
        case .googleSignIn:
            // Android covers the whole app; a full-height sheet is the iOS form of an in-app
            // sign-in page, and swiping it down is the back gesture that closed Android's.
            GoogleSignInScreen()
                .presentationDetents([.large])
        case .audioOutput:
            let washTint = artworkWash
            AudioOutputSheet(
                accountName: model.accounts.activeProfile?.name,
                makePipeline: { AudioPipelineSheet.build(player: player, settings: settings) },
                isPlaying: player.isPlaying,
                tintWash: washTint
            )
            .presentationBackground { PlayerSheetGlassBackdrop(tintWash: washTint) }
            .preferredColorScheme(.dark)
        case .partyInvite:
            NavigationStack { ListenTogetherScreen() }
        }
    }
}
