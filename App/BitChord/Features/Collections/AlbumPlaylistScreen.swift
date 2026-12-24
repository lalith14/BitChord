import BitChordCore
import Canvas
import InnerTube
import PlaybackQueue
import SwiftUI
import Theming

/// An album or playlist page (ports ui/screens/DetailScreen.kt's release half, placed the way
/// MainActivity.kt places it).
///
/// The sleeve sits below the navigation bar or extends behind it in full-screen mode.
/// Under the sleeve: title, credit,
/// metadata line, and `[Shuffle | Play | + Library]` across one bar, while Search, Sort, and More
/// live in the trailing navigation bar without the profile photo.
struct AlbumPlaylistScreen: View {
    let browseId: String
    let seed: BrowseItem?

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var opened = false
    @State private var loadedListener: String?
    @State private var query = ""
    /// Whether the header has gone under the bar, read only by ``DetailBar``: it flips mid-scroll,
    /// and read here it would rebuild the whole track list each time it did.
    @State private var bar = DetailBarState()
    @State private var trackList = ViewMemo<DetailTrackList.Input, DetailTrackList>()
    /// The album's looping clip over the sleeve, when its label published one.
    @State private var canvas: CanvasArtwork?
    @State private var failedCover: String?
    @FocusState private var searchFocused: Bool

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var reordering: Bool { model.router.detailReorderingBrowseId == browseId }
    private var searching: Bool { model.router.detailSearchingBrowseId == browseId }
    private var reduceMotion: Bool { settings.reduceAnimation || systemReduceMotion }

    private var page: DetailPage {
        store.page(browseId) ?? DetailPage(
            browseId: browseId, title: seed?.title ?? "", subtitle: seed?.subtitle ?? "",
            thumbnailUrl: seed?.thumbnailUrl, songs: .loading, type: type
        )
    }

    private var type: BrowseType { BrowseType.of(browseId: browseId, fallback: seed?.type ?? .playlist) }

    var body: some View {
        let page = page
        ArtworkPaletteReader(artwork: page.thumbnailUrl) { palette in
            ZStack {
                ReleaseBlurBackdrop(artwork: page.thumbnailUrl, palette: palette, reduceBlur: settings.reduceDynamicBlur)
                    .ignoresSafeArea()
                GeometryReader { proxy in
                    if reordering {
                        PlaylistReorderView(page: page, palette: palette,
                                            bottomInset: detailBottomInset(bottomInset: proxy.safeAreaInsets.bottom,
                                                                          isPlaying: player.currentSong != nil))
                            .toolbar(.hidden, for: .navigationBar)
                    } else {
                        content(page: page, palette: palette, size: proxy.size, topInset: proxy.safeAreaInsets.top,
                                bottomInset: proxy.safeAreaInsets.bottom)
                    }
                }
                // Named outside the scroll view: named on it, the space scrolls with the content and the
                // header's reading never moves.
                .coordinateSpace(name: "detail")
            }
            .environment(\.colorScheme, palette.background.luminance < 0.5 ? .dark : .light)
        }
        .modifier(DetailBar(state: bar, title: page.title, showsSystemBackground: false))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: page.thumbnailUrl) { failedCover = nil }
        .onChange(of: SpotifyBrowse.playlistId(from: browseId) == nil ? nil : model.spotifyConnection) {
            dismiss()
        }
        .onDisappear {
            if reordering { model.router.detailReorderingBrowseId = nil }
            if model.router.detailSearchingBrowseId == browseId {
                model.router.detailSearchingBrowseId = nil
            }
        }
        .task(id: store.service.listenerKey) {
            let listener = store.service.listenerKey
            let needsLoad = !opened
                || loadedListener != listener
                || store.page(browseId) == nil
                || (store.page(browseId)?.songs.isLoading == true && !store.isPageLoading(browseId))
            guard needsLoad else { return }
            opened = true
            loadedListener = listener
            await Task { await store.openPage(browseId, seed: seed, type: type) }.value
        }
        .task(id: CanvasQuery(type: page.type, title: page.title, credit: credit(of: page), enabled: canvasAllowed,
                              spotifyFirst: settings.prioritizeSpotifyCanvas, spotifyDisabled: settings.disableSpotifyCanvas)) {
            await loadCanvas(page: page)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.detail")
    }

    // MARK: - Content

    @ViewBuilder
    private func content(page: DetailPage, palette: ArtworkPalette, size: CGSize, topInset: CGFloat, bottomInset: CGFloat) -> some View {
        // Keep the title visible in wide windows, and never expand a placeholder.
        let viewportHeight = size.height + topInset + bottomInset
        let fullBleed = settings.fullBleedDetailArtwork && size.width <= viewportHeight * 0.62
            && page.thumbnailUrl?.isEmpty == false && page.thumbnailUrl != failedCover
        let sleeveSize = fullBleed ? size.width : framedSleeveSize(for: size)
        let tracks = trackList.value(for: DetailTrackList.Input(songs: page.songs.value ?? [], suggested: page.suggestedSongs,
                                                                sort: settings.detailSongSort(for: browseId), query: query),
                                     DetailTrackList.init)
        let suggested = tracks.suggested
        // Every row qualifies on a page that is itself a reading of this device, where the badge
        // would say nothing.
        let downloadedTint: Color? = LocalBrowseID.isLocal(browseId) ? nil : palette.accentColor

        ScrollViewReader { reader in
            ScrollView {
                // The header sits outside the lazy stack: it reports how far the page has scrolled,
                // and a lazy stack drops it once it is out of sight — which put the bar's title
                // back to hidden just as the header's own title had gone under it.
                VStack(spacing: 0) {
                    header(page: page, palette: palette, sleeveSize: sleeveSize, fullBleed: fullBleed,
                           topInset: topInset, songs: tracks.sorted, playtime: tracks.playtime)
                        .id("header")
                        .zIndex(1)
                    if searching {
                        DetailSearchField(query: $query, focused: $searchFocused, palette: palette, onClose: closeSearch)
                            .id("search")
                            .transition(
                                .asymmetric(
                                    insertion: .opacity.combined(with: .move(edge: .top)).combined(with: .scale(scale: 0.96, anchor: .top)),
                                    removal: .opacity.combined(with: .move(edge: .top))
                                )
                            )
                    }
                    LazyVStack(spacing: 0) {
                        if page.type == .album, let description = page.description, !description.isEmpty {
                            AboutSection(title: L10n.aboutAlbum, text: description, palette: palette)
                                .padding(.bottom, 12)
                        }
                        trackRows(page: page, palette: palette, queue: tracks.rows, numbers: tracks.numbers, downloadedTint: downloadedTint)
                        if !suggested.isEmpty {
                            DetailSectionHeading(title: L10n.suggested, palette: palette)
                            let current = PlayingMatch.index(in: suggested, current: player.currentSong)
                            ForEach(IndexedSong.list(suggested)) { entry in
                                let index = entry.index
                                let song = entry.song
                                SuggestedSongRow(song: song, isCurrent: current == index, palette: palette) {
                                    player.play(suggested, startAt: index, source: source(page))
                                } onMore: {
                                    openSongMenu(song, page: page)
                                } onAdd: {
                                    Task { await store.addSuggestedSong(browseId, song: song) }
                                }
                                .prefetchingCovers(after: index, in: suggested) { [$0.thumbnailUrl] }
                                if index < suggested.count - 1 { RowDivider(color: palette.dividerColor) }
                            }
                        }
                    }
                }
                .clipped()
                .animation(reduceMotion ? .linear(duration: 0.14) : .spring(response: 0.34, dampingFraction: 0.86), value: searching)
                .padding(.bottom, detailBottomInset(bottomInset: bottomInset, isPlaying: player.currentSong != nil))
            }
            .ignoresSafeArea(edges: .top)
            .detailHideTopScrollEdge()
            .scrollDismissesKeyboard(.interactively)
            .modifier(ScrollJumpLogger(title: page.title, rows: tracks.rows.count))
            .task(id: searching) {
                guard searching else {
                    searchFocused = false
                    if !query.isEmpty { query = "" }
                    return
                }
                do {
                    try await Task.sleep(for: .milliseconds(45))
                } catch {
                    return
                }
                guard !Task.isCancelled, searching else { return }
                let topClearance = topInset + 58
                let fraction = viewportHeight > 56 ? min(0.45, max(0, topClearance / (viewportHeight - 56))) : 0
                withAnimation(reduceMotion ? .linear(duration: 0.12) : .easeInOut(duration: 0.28)) {
                    reader.scrollTo("search", anchor: UnitPoint(x: 0.5, y: fraction))
                }
                do {
                    try await Task.sleep(for: .milliseconds(160))
                } catch {
                    return
                }
                guard !Task.isCancelled, searching else { return }
                searchFocused = true
            }
        }
        .overlay(alignment: .top) {
            DetailTopBarFadeScrim(bar: bar, palette: palette, topInset: topInset, fullBleed: fullBleed)
        }
    }

    private func framedSleeveSize(for size: CGSize) -> CGFloat {
        let widthCap = size.width * 0.76
        let heightCap = size.height * 0.46
        return max(140, min(widthCap, min(heightCap, 380)))
    }

    private func header(page: DetailPage, palette: ArtworkPalette, sleeveSize: CGFloat, fullBleed: Bool,
                        topInset: CGFloat, songs: [Song], playtime: String?) -> some View {
        let lines = DetailText.headerLines(subtitle: page.subtitle, type: page.type, trackCount: songs.count,
                                           playtime: playtime)
        // A browse card's subtitle sometimes omits the artist; the tracks know who it is.
        let credit = lines.credit.isEmpty ? (songs.first?.artist ?? "") : lines.credit
        let artist = songs.first
        let overlap: CGFloat = fullBleed ? 44 : 0
        let artwork = ArtworkImage(page.thumbnailUrl, pixels: fullBleed ? ArtworkSize.player : ArtworkSize.header,
                                   cornerRadius: 0, onLoadFailure: { failedCover = page.thumbnailUrl })
            .frame(width: sleeveSize, height: sleeveSize)
            .overlay {
                if let canvas {
                    PlayerCanvasView(canvas: canvas, isPlaying: true)
                        .accessibilityIdentifier("detail.canvas")
                }
            }
            .background(palette.elevatedColor)
        return VStack(spacing: 0) {
            if fullBleed {
                artwork
                    .clipped()
                    .mask(Self.coverFade)
                    .padding(.bottom, -overlap)
            } else {
                let sleeveShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                artwork
                    .clipShape(sleeveShape)
                    .overlay(sleeveShape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.65))
                    .shadow(color: .black.opacity(0.38), radius: 18, y: 10)
                    .padding(.top, topInset + 56)
            }

            VStack(spacing: 0) {
                Text(page.title)
                    .font(CollectionsType.headline)
                    .foregroundStyle(palette.onBackgroundColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("detail.title")
                if !credit.isEmpty {
                    creditLine(credit, artist: artist, palette: palette)
                        .padding(.top, 2)
                }
                if !lines.meta.isEmpty {
                    Text(lines.meta)
                        .font(CollectionsType.labelSmall)
                        .tracking(0.7)
                        .foregroundStyle(palette.onBackgroundVariantColor)
                        .lineLimit(1)
                        .padding(.top, 5)
                }
                if !songs.isEmpty {
                    actionRow(page: page, songs: songs)
                        .padding(.top, 18)
                }
            }
            .padding(.top, 20)
            .padding(.horizontal, CollectionsMetrics.headerGutter)
            .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity)
        // Hysteresis prevents rapid toggling at the scroll threshold (e.g. during search scroll).
        .onGeometryChange(for: CGFloat.self, of: { geometry in
            let inset = fullBleed ? topInset + 56 + overlap : 0
            return -geometry.frame(in: .named("detail")).minY + inset - sleeveSize
        }) { offset in
            guard sleeveSize > 0 else { return }
            if !bar.scrolled, offset > 28 {
                bar.scrolled = true
            } else if bar.scrolled, offset < 10 {
                bar.scrolled = false
            }
        }
    }

    /// Fade the still and the canvas together over the bottom 42% of the square.
    private static let coverFade = LinearGradient(
        stops: (0...16).map { index in
            let t = Double(index) / 16
            let opacity = 1 - t * t * t * (t * (6 * t - 15) + 10)
            return Gradient.Stop(color: .black.opacity(opacity), location: 0.58 + 0.42 * t)
        },
        startPoint: .top, endPoint: .bottom
    )

    @ViewBuilder
    private func creditLine(_ credit: String, artist: Song?, palette: ArtworkPalette) -> some View {
        let text = Text(credit)
            .font(CollectionsType.body)
            .foregroundStyle(palette.onBackgroundVariantColor)
            .lineLimit(1)
        if let artist, let id = artist.artistId, !id.isEmpty {
            Button {
                model.router.open(.artist(browseId: id, seed: BrowseItem(browseId: id, title: artist.artist, subtitle: L10n.artist,
                                                                          thumbnailUrl: nil, type: .artist)))
            } label: { text }
                .buttonStyle(.plain)
                .accessibilityIdentifier("detail.credit")
        } else {
            text
        }
    }

    /// Release bar matching Android (`DetailScreen.kt`): `[Shuffle (50pt) | Wide White ▶ Play | + Library (50pt)]`,
    /// or `[Wide White ▶ Play | Glass Shuffle]` when the release is already local on-device.
    private func actionRow(page: DetailPage, songs: [Song]) -> some View {
        let library = store.service.isSignedIn ? page.library : nil
        let isLocal = LocalBrowseID.isLocal(browseId) || SpotifyBrowse.playlistId(from: browseId) != nil
        let playable = SpotifySongMarker.playableSongs(in: songs)
        return HStack(spacing: 14) {
            if isLocal {
                PlayPill(expanded: true, size: 50) {
                    if playable.isEmpty {
                        store.notify(L10n.spotifyMatchingTracks, AppSymbol.musicNote)
                    } else {
                        player.play(playable, startAt: 0, source: source(page))
                    }
                }
                DetailSecondaryPill(symbol: AppSymbol.shuffle, label: L10n.shuffle, size: 50, identifier: "detail.shuffle") {
                    if playable.isEmpty {
                        store.notify(L10n.spotifyMatchingTracks, AppSymbol.musicNote)
                    } else {
                        player.shufflePlay(playable, source: source(page))
                    }
                }
            } else {
                CircleIconButton(symbol: AppSymbol.shuffle, label: L10n.shuffle, size: 50, haptic: .resume, identifier: "detail.shuffle") {
                    player.shufflePlay(songs, source: source(page))
                }
                PlayPill(expanded: true, size: 50) {
                    player.play(songs, startAt: 0, source: source(page))
                }
                CircleIconButton(
                    symbol: library?.saved == true ? AppSymbol.check : AppSymbol.plus,
                    label: library?.saved == true ? L10n.removeFromLibrary : L10n.addToLibrary,
                    size: 50,
                    haptic: library?.saved == true ? .toggleOff : .toggleOn,
                    enabled: library != nil,
                    identifier: "detail.library"
                ) {
                    Task { await store.toggleLibrary(browseId) }
                }
            }
        }
        .frame(maxWidth: 420)
        .padding(.horizontal, CollectionsMetrics.headerGutter)
    }

    @ViewBuilder
    private func trackRows(page: DetailPage, palette: ArtworkPalette, queue: [Song], numbers: [String: Int],
                           downloadedTint: Color?) -> some View {
        switch page.songs {
        case .loading:
            ForEach(0..<8, id: \.self) { _ in SongRowSkeleton() }
        case .error(let message):
            if SpotifyBrowse.playlistId(from: browseId) != nil {
                MessageState(message: message, actionLabel: L10n.retry, action: {
                    Task { await store.openPage(browseId, seed: seed, type: type) }
                }, textColor: palette.onBackgroundVariantColor)
            } else {
                MessageState(message: message, textColor: palette.onBackgroundVariantColor)
            }
        case .success(let all):
            // Every row on an album carries the same sleeve, so an album numbers its rows instead.
            let numbered = page.type == .album
            if queue.isEmpty && !all.isEmpty {
                MessageState(message: L10n.nothingMatches(query), textColor: palette.onBackgroundVariantColor)
            }
            // Keep the tapped occurrence when unavailable tracks have been filtered out.
            let playableIndices = queue.indices.filter { !SpotifySongMarker.isUnplayable(queue[$0]) }
            let playableQueue = playableIndices.map { queue[$0] }
            let active = PlayingMatch.index(in: playableQueue, current: player.currentSong,
                                            preferredIndex: player.currentSong?.playbackSourceId == browseId ? player.currentIndex : nil)
            let current = active.map { playableIndices[$0] }
            ForEach(IndexedSong.list(queue)) { entry in
                let song = entry.song
                let isPending = SpotifySongMarker.isPending(song)
                let isMissing = SpotifySongMarker.isMissing(song)
                let isUnplayable = isPending || isMissing
                CollectionsSongRow(
                    song: numbered ? song : song.withFallbackArtwork(page.thumbnailUrl),
                    isCurrent: current == entry.index,
                    // The track's place on the release, not in what a filter or sort left.
                    trackNumber: numbered ? numbers[song.videoId] : nil,
                    subtitleColor: palette.onBackgroundVariantColor,
                    titleColor: palette.onBackgroundColor,
                    downloadedTint: downloadedTint,
                    activeTint: palette.accentColor,
                    swipeToQueue: !isUnplayable
                ) {
                    if isPending {
                        store.notify(L10n.spotifyMatchingTracks, AppSymbol.musicNote)
                    } else if isMissing {
                        store.notify(L10n.spotifyTrackUnavailable, nil)
                    } else if let targetIndex = playableIndices.firstIndex(of: entry.index) {
                        player.play(playableQueue, startAt: targetIndex, source: source(page))
                    }
                } onMore: {
                    if !isUnplayable {
                        openSongMenu(song, page: page)
                    }
                }
                .opacity(isMissing ? 0.45 : (isPending ? 0.72 : 1.0))
                // An album's rows are numbered and draw no cover.
                .prefetchingCovers(after: entry.index, in: numbered ? [] : queue) {
                    [$0.withFallbackArtwork(page.thumbnailUrl).thumbnailUrl]
                }
                if entry.index < queue.count - 1 { RowDivider(color: palette.dividerColor) }
            }
        }
    }

    // MARK: - Canvas

    private struct CanvasQuery: Equatable {
        let type: BrowseType
        let title: String
        let credit: String
        let enabled: Bool
        let spotifyFirst: Bool
        let spotifyDisabled: Bool
    }

    /// The animated-canvas switch, with the player's Wi-Fi-only rule (Settings' "over cellular"
    /// switch) — a looping clip re-fetched on every loop is the same data cost on either page.
    private var canvasAllowed: Bool {
        CanvasPolicy.isAllowed(animatedCanvas: settings.animatedCanvas, canvasOverCellular: settings.canvasOverCellular,
                               network: model.network.status)
    }

    /// The credit line as the header shows it: the card's, or failing that the tracks' own artist.
    private func credit(of page: DetailPage) -> String {
        let lines = DetailText.headerLines(subtitle: page.subtitle, type: page.type, trackCount: page.songs.value?.count ?? 0)
        return lines.credit.isEmpty ? (page.songs.value?.first?.artist ?? "") : lines.credit
    }

    /// Animated cover art on the header, as the player has (DetailScreen.kt): albums only — a
    /// playlist's artwork is a collage, and nobody publishes a clip for one. Runs again when the
    /// credit fills in with the tracks, keeping a clip already playing if that pass finds nothing.
    private func loadCanvas(page: DetailPage) async {
        if settings.disableSpotifyCanvas, canvas?.source == .spotify { canvas = nil }
        guard canvasAllowed, page.type == .album else {
            canvas = nil
            return
        }
        let credit = credit(of: page)
        // Nothing to search by until the header or the tracks have said whose album this is.
        guard !page.title.isEmpty, !credit.isEmpty else { return }
        let found = await store.service.albumCanvas(page.title, artist: credit, spotifyFirst: settings.prioritizeSpotifyCanvas)
        guard !Task.isCancelled else { return }
        if let found { canvas = found }
    }

    // MARK: - Actions

    private func source(_ page: DetailPage) -> QueueSource {
        QueueSource(title: page.title, type: .browse, id: browseId)
    }

    private func closeSearch() {
        searchFocused = false
        withAnimation(reduceMotion ? .linear(duration: 0.14) : .spring(response: 0.30, dampingFraction: 0.88)) {
            model.router.detailSearchingBrowseId = nil
            query = ""
        }
    }

    /// An album page's rows carry no album name of their own, so the page title is stamped on as
    /// they leave for the track menu or the download queue (MainActivity's `withAlbum`).
    private func withAlbum(_ song: Song, page: DetailPage) -> Song {
        guard page.type == .album, song.albumName == nil else { return song }
        var copy = song
        copy.albumName = page.title
        return copy
    }

    private func openSongMenu(_ song: Song, page: DetailPage) {
        let prepared = withAlbum(song, page: page).withFallbackArtwork(page.thumbnailUrl)
        model.router.present(.songActions(prepared))
    }
}

/// Whether an album or playlist page has scrolled its header under the bar.
@MainActor
@Observable
final class DetailBarState {
    var scrolled = false
}

/// The bar's title and fade chrome without toggling UIKit's `toolbarBackground` on release
/// pages (which causes a jarring bar snap during scroll and inline-search transitions). Compact
/// widths crossfade `.principal` smoothly; regular widths (iPad) leave the center clear for the tab pill.
struct DetailBar: ViewModifier {
    let state: DetailBarState
    let title: String
    var showsSystemBackground: Bool = true
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        if showsSystemBackground {
            content
                .navigationTitle(state.scrolled ? title : "")
                .toolbarBackground(state.scrolled ? .visible : .hidden, for: .navigationBar)
        } else {
            content
                .navigationTitle(sizeClass == .compact ? "" : (state.scrolled ? title : ""))
                .toolbarBackground(.hidden, for: .navigationBar)
                .toolbar {
                    if sizeClass == .compact {
                        ToolbarItem(placement: .principal) {
                            Text(title)
                                .font(.headline)
                                .lineLimit(1)
                                .opacity(state.scrolled ? 1 : 0)
                                .animation(.easeInOut(duration: 0.22), value: state.scrolled)
                        }
                    }
                }
        }
    }
}

/// Keep status icons readable over bright artwork, then strengthen the fade for the scrolled title.
private struct DetailTopBarFadeScrim: View {
    var glass = GlassAppearance()
    let bar: DetailBarState
    let palette: ArtworkPalette
    let topInset: CGFloat
    let fullBleed: Bool

    var body: some View {
        let dark = palette.background.luminance < 0.5
        let edgeColor = dark ? Color(red: 0.04, green: 0.04, blue: 0.05) : palette.backgroundColor
        LinearGradient(
            stops: [
                .init(color: edgeColor.opacity(0.92), location: 0),
                .init(color: edgeColor.opacity(0.68), location: 0.62),
                .init(color: .clear, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .opacity(glass.progressive ? 0.52 : 1)
        .background { if glass.progressive { TopEdgeBlur() } }
        .frame(height: topInset + 58)
        .ignoresSafeArea(edges: .top)
        .opacity(bar.scrolled ? 1 : (fullBleed ? 0.55 : 0))
        .animation(.easeInOut(duration: 0.22), value: bar.scrolled)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The filter box under the header while the search circle is lit (DetailScreen.kt's
/// DetailSearchField): live rather than submit-on-enter, since the list is already in memory. Its
/// ✕ clears the text, or closes the search when there is nothing to clear.
struct DetailSearchField: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    let palette: ArtworkPalette
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: AppSymbol.search)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.onBackgroundVariantColor)
            TextField(L10n.searchThisList, text: $query)
                .font(CollectionsType.body)
                .foregroundStyle(palette.onBackgroundColor)
                .tint(palette.accentColor)
                .focused(focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("detail.searchField")
            Button {
                if query.isEmpty { onClose() } else { query = "" }
            } label: {
                Image(systemName: AppSymbol.close)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(query.isEmpty ? L10n.closeSearch : L10n.clearSearch)
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(palette.elevatedColor.opacity(0.62), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        .padding(.horizontal, CollectionsMetrics.headerGutter)
        .padding(.bottom, 10)
    }
}

extension Song {
    /// A playlist row with no cover of its own borrows the page's.
    func withFallbackArtwork(_ fallback: String?) -> Song {
        guard thumbnailUrl == nil, let fallback else { return self }
        var copy = self
        copy.thumbnailUrl = fallback
        return copy
    }
}

extension View {
    /// No system scroll edge effect over a page whose artwork runs up under the bar: with Reduce
    /// Transparency on it is a solid band that cuts the picture off in a straight line.
    @ViewBuilder
    func detailHideTopScrollEdge() -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectHidden(true, for: .top)
        } else {
            self
        }
    }
}


/// Logs the list jumping while it is being scrolled: one frame moving it further than a finger
/// or a fling does. Rows are estimated at 64 points. Only where iOS reports scroll phases (18+).
private struct ScrollJumpLogger: ViewModifier {
    let title: String
    let rows: Int
    @State private var scrolling = false
    @State private var offset: CGFloat = 0
    @State private var startedAt: CGFloat?

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollPhaseChange { _, phase in
                    scrolling = phase == .interacting || phase == .decelerating
                    // One line per scroll: where it started and where it came to rest, so a
                    // swipe that didn't move the list shows as "from song 12 to song 12".
                    if phase == .interacting, startedAt == nil { startedAt = offset }
                    if phase == .idle, let from = startedAt {
                        startedAt = nil
                        TrackLog.d("Playlist", "'\(title)': scrolled from about song \(max(0, Int(from / 64))) to song "
                            + "\(max(0, Int(offset / 64))) of \(rows)", about: nil)
                    }
                }
                .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { old, new in
                    offset = new
                    guard scrolling, abs(new - old) > 500 else { return }
                    TrackLog.w("Playlist", "'\(title)': the list jumped while scrolling, from about song "
                        + "\(max(0, Int(old / 64))) to song \(max(0, Int(new / 64))) of \(rows)", about: nil)
                }
        } else {
            content
        }
    }
}
