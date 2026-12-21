import BitChordCore
import Downloads
import InnerTube
import Replay
import SwiftUI

/// The Library tab (ports ui/screens/LibraryScreen.kt, placed the way MainActivity.kt places it).
///
/// Top to bottom, as on Android: the page title; Replay — its headline cards once there is
/// listening to show, a single banner before that; the On device shelf (Downloads, Local music,
/// WebDAV, SMB, then every playlist downloaded whole); and then, signed out, the sign-in prompt —
/// or, signed in, the account's shelves: Playlists (always drawn, led by the New playlist tile,
/// pinned playlists first — Liked Music is one of its cards), Albums, Artists, Subscriptions… Each
/// row stops at five cards with "Show all" opening the rest as a grid. Holding a card opens its
/// menu; pull to refresh fetches the feed again. The History button, the download manager and the
/// account photo are the shared top bar's (Features/Account).
struct LibraryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    var body: some View {
        let store = store
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ReplayEntry(cards: store.replayCards, holder: store.service.accountName,
                            memberSince: store.replayMemberSince) { _ in
                    model.router.open(.replay)
                }
                LibraryOnDeviceList(
                    settings: settings,
                    onOpenRoute: { model.router.open($0) }
                )
                .padding(.bottom, 18)
                if !store.service.downloadedPlaylists.isEmpty {
                    let downloadedShelf = LibraryShelves.downloadedPlaylists(store.service.downloadedPlaylists)
                    LibraryGridShelf(shelf: downloadedShelf, onOpen: open, onLongPress: longPress) {
                        showAll(downloadedShelf)
                    }
                }
                if !store.service.localPlaylists.isEmpty {
                    let localShelf = LibraryShelves.localPlaylists(store.service.localPlaylists)
                    LibraryGridShelf(shelf: localShelf, onOpen: open, onLongPress: longPress) {
                        showAll(localShelf)
                    }
                }
                if !store.service.isSignedIn {
                    MessageState(message: L10n.librarySignInDescription, actionLabel: L10n.signIn) {
                        model.router.present(.googleSignIn)
                    }
                    Button {
                        Haptics.shared.play(.tap)
                        model.router.present(.spotifyImport)
                    } label: {
                        Label(L10n.spotifyImportTitle, systemImage: "link.badge.plus")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
                    .padding(.bottom, 18)
                    .accessibilityIdentifier("library.importSpotifySignedOut")
                } else {
                    switch store.library {
                    case .loading:
                        ForEach(0..<3, id: \.self) { _ in ShelfSkeleton().padding(.bottom, 26) }
                    case .error(let message):
                        MessageState(message: message, actionLabel: L10n.retry) {
                            Task { await store.loadLibrary() }
                        }
                    case .success(let page):
                        accountShelves(page)
                    }
                }
            }
        }
        .collectionsListBottomInset()
        .navigationTitle(L10n.library)
        .navigationBarTitleDisplayMode(.large)
        .refreshable {
            async let replay: Void = store.loadReplay()
            if store.service.isSignedIn { await store.refreshLibrary() }
            await replay
        }
        .task(id: store.service.listenerKey) {
            await store.loadLibraryIfNeeded()
            await store.libraryShown()
            let hidden = hiddenShelfTitles
            if !hidden.isEmpty {
                TrackLog.d("Library", "Library opened with these rows hidden by setting: \(hidden.sorted().joined(separator: ", "))", about: nil)
            }
        }
        .task { await store.loadReplay() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.library")
    }

    /// Shelves the "Hide ..." settings drop: Artists, Subscriptions and Podcasts. (Duduron's
    /// BitChord-iOS fork.) Kept out of the `@ViewBuilder` below, where an `insert` reads as a view.
    private var hiddenShelfTitles: Set<String> {
        var hidden: Set<String> = []
        if settings.hideLibraryArtists { hidden.insert("Artists") }
        if settings.hideLibrarySubscriptions { hidden.insert("Subscriptions") }
        if settings.hideLibraryPodcasts { hidden.insert("Podcasts") }
        return hidden
    }

    @ViewBuilder
    private func accountShelves(_ page: LibraryPage) -> some View {
        let pinned = settings.pinnedPlaylists
        let playlistsTitle = YTMusicRepository.playlistsShelfTitle
        // A fresh account has no Playlists shelf at all — and is the one most in need of the tile
        // that makes one, so the row is drawn either way.
        if !page.shelves.contains(where: { $0.title == playlistsTitle }) {
            let empty = HomeShelf(title: playlistsTitle, items: [])
            playlistShelf(empty, pinned: pinned)
        }
        let hidden = hiddenShelfTitles
        let shelves = page.shelves.filter { !hidden.contains($0.title) }
        ForEach(Array(shelves.enumerated()), id: \.element.title) { _, shelf in
            if shelf.title == playlistsTitle {
                playlistShelf(shelf.pinnedFirst(pinned), pinned: pinned)
            } else {
                LibraryGridShelf(shelf: shelf, onOpen: open, onLongPress: longPress) { showAll(shelf) }
            }
        }
    }

    /// The one shelf that can be written to: puts the tile that creates a playlist at the end.
    private func playlistShelf(_ shelf: HomeShelf, pinned: [String]) -> some View {
        LibraryGridShelf(shelf: shelf, pinned: pinned, onOpen: open, onLongPress: longPress, trailing: {
            HStack(alignment: .top, spacing: CollectionsMetrics.gridSpacing) {
                NewShelfCard(label: L10n.newPlaylist, subtitle: L10n.savedToYoutubeMusic) {
                    model.router.present(.playlistPicker([]))
                }
                NewShelfCard(label: L10n.spotifyImportTitle, subtitle: L10n.spotify, symbol: "link.badge.plus") {
                    model.router.present(.spotifyImport)
                }
            }
        }, onShowAll: { showAll(shelf) })
    }

    private func open(_ item: ShelfItem) {
        guard let browse = item.asBrowseItem() else { return }
        model.router.open(AppRoute.browse(browse.browseId, seed: browse))
    }

    /// Holding a card (MainActivity's `onBrowseLongPress`): the album or playlist menu. An artist is a
    /// selection of work rather than a running order, so holding one does nothing.
    private func longPress(_ item: ShelfItem) {
        guard let browse = item.asBrowseItem(), browse.type != .artist, browse.browseId != LocalBrowseID.offlineBackup else { return }
        Haptics.shared.play(.select)
        model.router.present(.browseActions(browse))
    }

    private func showAll(_ shelf: HomeShelf) {
        model.router.open(.libraryShowAll(browseId: LibraryShelves.key(for: shelf), title: localizedLibraryShelfTitle(shelf.title)))
    }
}

/// Where the Library's shelves come from, shared with the "Show all" page.
enum LibraryShelves {
    /// "Show all" keys for the Library's own shelves; anything else a Show all page is handed is a
    /// real browse id (a Home shelf's "more").
    static let keyPrefix = "library:shelf:"

    static func key(for shelf: HomeShelf) -> String { keyPrefix + shelf.title }

    @MainActor
    static func localPlaylists(_ playlists: [LocalPlaylistStore.LocalPlaylist]) -> HomeShelf {
        let items = playlists.map { playlist in
            ShelfItem(
                title: playlist.title,
                subtitle: playlist.songs.isEmpty ? L10n.savedToDevice : L10n.songCountPlural(playlist.songs.count),
                thumbnailUrl: playlist.thumbnailUrl ?? playlist.songs.first?.thumbnailUrl,
                videoId: nil,
                browseId: playlist.browseId
            )
        }
        return HomeShelf(title: L10n.importedPlaylists, items: items)
    }

    static func downloadedPlaylists(_ downloadedPlaylists: [SavedCollection]) -> HomeShelf {
        let playlists = downloadedPlaylists.map { playlist in
            ShelfItem(title: playlist.title, subtitle: playlist.subtitle.isEmpty ? L10n.downloadedPlaylist : playlist.subtitle,
                      thumbnailUrl: playlist.thumbnailUrl, videoId: nil, browseId: LocalBrowseID.playlistPrefix + playlist.id)
        }
        return HomeShelf(title: L10n.downloadedPlaylist, items: playlists)
    }

    /// The On device shelf (LibraryScreen.kt): the two device folders, the two network shares
    /// (saying whether they are set up), then each playlist downloaded whole — billed with the
    /// credit it was downloaded with, which is also what its page reads its header from.
    @MainActor
    static func onDevice(settings: AppSettings, downloadedPlaylists: [SavedCollection]) -> HomeShelf {
        let remotes: [ShelfItem] = [
            ShelfItem(title: L10n.webdav, subtitle: settings.webdavUrl.isEmpty ? L10n.webdavNotConfigured : L10n.webdavSubtitle,
                      thumbnailUrl: nil, videoId: nil, browseId: LocalBrowseID.webDAV),
            ShelfItem(title: L10n.smb, subtitle: settings.smbHost.isEmpty || settings.smbShare.isEmpty ? L10n.smbNotConfigured : L10n.smbSubtitle,
                      thumbnailUrl: nil, videoId: nil, browseId: LocalBrowseID.smb),
        ]
        let playlists = downloadedPlaylists.map { playlist in
            ShelfItem(title: playlist.title, subtitle: playlist.subtitle.isEmpty ? L10n.downloadedPlaylist : playlist.subtitle,
                      thumbnailUrl: playlist.thumbnailUrl, videoId: nil, browseId: LocalBrowseID.playlistPrefix + playlist.id)
        }
        return HomeShelf(title: L10n.onDevice, items: [
            ShelfItem(title: L10n.downloads, subtitle: L10n.downloadedSongs, thumbnailUrl: nil, videoId: nil, browseId: LocalBrowseID.downloads),
            ShelfItem(title: L10n.localMusic, subtitle: L10n.audioFilesOnDevice, thumbnailUrl: nil, videoId: nil, browseId: LocalBrowseID.all),
            ShelfItem(title: DownloadsText.offlineBackup, subtitle: DownloadsText.offlineBackupSubtitle, thumbnailUrl: nil, videoId: nil,
                      browseId: LocalBrowseID.offlineBackup),
        ] + remotes + playlists)
    }
}

/// A Library shelf (LibraryScreen.kt's LibraryGridShelf): the heading with "Show all" when more
/// than five slots' worth is there, and a sideways row of at most five cards — a trailing card
/// counting against the cap.
struct LibraryGridShelf<Trailing: View>: View {
    @Environment(PlayerController.self) private var player
    let shelf: HomeShelf
    var pinned: [String] = []
    let onOpen: (ShelfItem) -> Void
    let onLongPress: (ShelfItem) -> Void
    let trailing: Trailing?
    let onShowAll: () -> Void

    init(shelf: HomeShelf, pinned: [String] = [], onOpen: @escaping (ShelfItem) -> Void, onLongPress: @escaping (ShelfItem) -> Void,
         @ViewBuilder trailing: () -> Trailing, onShowAll: @escaping () -> Void) {
        self.shelf = shelf
        self.pinned = pinned
        self.onOpen = onOpen
        self.onLongPress = onLongPress
        self.trailing = trailing()
        self.onShowAll = onShowAll
    }

    var body: some View {
        let row = shelf.libraryRow(hasLeadingCard: trailing != nil)
        let playing = PlayingMatch.shelf(row.items, current: player.currentSong)
        VStack(alignment: .leading, spacing: 0) {
            CollectionsSectionHeader(title: localizedLibraryShelfTitle(shelf.title), subtitle: shelf.subtitle,
                                     onShowAll: row.showsShowAll ? onShowAll : nil)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: CollectionsMetrics.gridSpacing) {
                    ForEach(Array(row.items.enumerated()), id: \.offset) { index, item in
                        LibraryShelfCard(item: item, isCurrent: playing.contains(index), isPinned: item.browseId.map(pinned.contains) ?? false)
                            .heldContextTrigger(
                                enabled: item.hasCardMenu && item.browseId != LocalBrowseID.offlineBackup,
                                onTap: { onOpen(item) },
                                onHold: { onLongPress(item) }
                            )
                            .accessibilityAddTraits(.isButton)
                            .accessibilityIdentifier("libraryCard")
                    }
                    if let trailing { trailing }
                }
                .padding(.horizontal, CollectionsMetrics.gutter)
            }
            .scrollClipDisabled()
        }
        .padding(.bottom, 26)
        // A container, so the heading's Show all and the cards keep their own identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("libraryShelf")
    }
}

extension LibraryGridShelf where Trailing == EmptyView {
    init(shelf: HomeShelf, pinned: [String] = [], onOpen: @escaping (ShelfItem) -> Void, onLongPress: @escaping (ShelfItem) -> Void,
         onShowAll: @escaping () -> Void) {
        self.shelf = shelf
        self.pinned = pinned
        self.onOpen = onOpen
        self.onLongPress = onLongPress
        self.trailing = nil
        self.onShowAll = onShowAll
    }
}

/// Clean Apple Music / Android-style Library rows for Downloads, Local Music, and configured network shares.
private struct LibraryOnDeviceList: View {
    let settings: AppSettings
    let onOpenRoute: (AppRoute) -> Void

    private struct RowItem: Identifiable {
        let id: String
        let symbol: String?
        let title: String
        let route: AppRoute
    }

    private var rows: [RowItem] {
        var list: [RowItem] = [
            RowItem(id: "downloads", symbol: "arrow.down.to.line", title: L10n.downloads, route: .downloads),
            RowItem(id: "localMusic", symbol: "folder.fill", title: L10n.localMusic, route: .localMusic),
            RowItem(id: "spotify", symbol: "music.note.list", title: L10n.spotify, route: .spotify),
        ]
        if settings.showCacheFolder {
            list.append(RowItem(id: "cachedSongs", symbol: nil, title: DownloadsText.offlineBackup, route: .offlineBackup))
        }
        if !settings.webdavUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            list.append(RowItem(id: "webdav", symbol: "server.rack", title: L10n.webdav, route: .networkLibrary(.webDAV)))
        }
        if !settings.smbHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !settings.smbShare.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            list.append(RowItem(id: "smb", symbol: "externaldrive.fill", title: L10n.smb, route: .networkLibrary(.smb)))
        }
        return list
    }

    var body: some View {
        let items = rows
        VStack(spacing: 0) {
            ForEach(items) { row in
                Button {
                    Haptics.shared.play(.tap)
                    onOpenRoute(row.route)
                } label: {
                    HStack(spacing: 14) {
                        Group {
                            if let symbol = row.symbol {
                                Image(systemName: symbol)
                                    .font(.system(size: 17, weight: .semibold))
                            } else {
                                CacheStorageMark().frame(width: 20, height: 16)
                            }
                        }
                        .foregroundStyle(.primary)
                        .frame(width: 26)
                        .accessibilityHidden(true)
                        Text(row.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, CollectionsMetrics.gutter)
                    .frame(minHeight: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("library.row.\(row.id)")
                if row.id != items.last?.id {
                    Divider()
                        .padding(.leading, CollectionsMetrics.gutter + 40)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.onDeviceRows")
    }
}
