import BitChordCore
import Foundation
import InnerTube
import os

private let homeFeedLog = Logger(subsystem: "com.music.bitchord", category: "HomeFeed")

/// Home's feed (ports the home half of ui/MainViewModel.kt: `loadHome`, `refreshHome`,
/// `loadMoreHome`, `publishHomeShelves`).
///
/// The first page is a fan-out, each part published as it lands: YouTube Music's core feed, one
/// browse per supplement (New releases, Explore), and — signed in — "Recently played", which owns
/// the head of the page and has its own skeleton there. Shelves are de-duplicated by title across
/// all of them, and a newer load (or a different listener) makes every older answer harmless.
@MainActor
@Observable
final class HomeFeedModel {
    /// A category has its own shelves and continuation. The main feed owns the chip row.
    let category: HomeChip?
    private(set) var chips: [HomeChip] = []
    private(set) var state: LoadState<[HomeShelf]> = .loading
    /// Recents or a supplement can arrive before the main request that supplies Speed dial.
    private(set) var awaitingInitialHome = true
    /// Signed in and the history request is still out: Recents' skeleton leads the page.
    private(set) var recentlyPlayedLoading = false
    /// Pull to refresh in flight (the content stays up).
    private(set) var refreshing = false
    /// Whether the tail should show a loading shelf: a continuation page, or a first-page request
    /// still on its way (Android's `homeLoadingMore`).
    var loadingMore: Bool { pagingMore || pendingShelves > 0 }
    /// The listener the current feed belongs to; a change reloads.
    private(set) var loadedFor: String??
    /// The page each listener had when we left them, keyed by `listenerKey`, so switching back
    /// paints at once while the first page is fetched behind it (beyond Android, whose
    /// `ListenerSnapshot` has no home). The key is `loadedFor`, whose page is on screen, so one
    /// listener's shelves are never filed under another's. Signing out drops them all.
    private var snapshots: [String: [HomeShelf]] = [:]

    private(set) var continuation: String?
    private var pagingMore = false
    private(set) var pageFailed = false
    private var pendingShelves = 0
    private var seenTitles: Set<String> = []
    private var generation = 0
    private let allSupplementIds: [String]
    /// Pure YouTube (Settings): only YouTube Music's own Home, its sections as sent — no Recents,
    /// no New releases or Explore supplements, no section dropped for overlapping another.
    var pureYouTube = false
    private var supplementIds: [String] { pureYouTube ? [] : allSupplementIds }
    private static let recentsFeedKey = "recents"

    /// Keep the fetched shelves intact so changing preferences never needs a reload.
    func visibleShelves(hideRecents: Bool, hideVideos: Bool) -> [HomeShelf] {
        guard let shelves = state.value else { return [] }
        guard hideRecents || hideVideos else { return shelves }
        return shelves.compactMap { shelf in
            if hideRecents && shelf.feedKey == Self.recentsFeedKey { return nil }
            guard hideVideos else { return shelf }
            guard shelf.layout != .video else { return nil }
            var filtered = shelf
            filtered.items.removeAll { $0.isVideo }
            return filtered.items.isEmpty ? nil : filtered
        }
    }

    init(category: HomeChip? = nil, supplementIds: [String] = BrowseCatalogDefaults.homeSupplementBrowseIds) {
        self.category = category
        self.allSupplementIds = supplementIds
    }

    /// Refresh in place, retaining the last usable page if YouTube is temporarily unavailable.
    func loadCategory(_ catalog: YTMusicRepository) async {
        guard let category, !refreshing else { return }
        generation += 1
        let mine = generation
        refreshing = true
        pagingMore = false
        pageFailed = false
        if state.value == nil { state = .loading }
        defer { refreshing = false }
        do {
            let page = try await catalog.home(category: category)
            guard generation == mine, !Task.isCancelled else { return }
            var titles = Set<String>()
            let shelves = page.shelves.map(Self.dedupedItems).filter {
                !$0.items.isEmpty && titles.insert($0.feedKey).inserted
            }
            if shelves.isEmpty, state.value?.isEmpty == false { return }
            seenTitles = titles
            continuation = shelves.isEmpty ? nil : page.continuation
            state = .success(shelves)
        } catch {
            guard generation == mine, !Task.isCancelled else { return }
            homeFeedLog.error("Home category failed: \(error.localizedDescription, privacy: .public)")
            if state.value == nil { state = .error(BrowseErrorText.friendly(error)) }
        }
    }

    /// Whether the feed was loaded for `listener` (nil = signed out).
    func isLoaded(for listener: String?) -> Bool { loadedFor == .some(listener) }

    /// The first page, from scratch: the page drops back to its skeleton, or, for a listener we
    /// switched away from, to the shelves they had then.
    func load(_ catalog: BrowseCatalog, listener: String?, signedIn: Bool) async {
        if listener == nil {
            snapshots.removeAll()
        } else if case .some(.some(let leaving)) = loadedFor, leaving != listener, let shelves = state.value {
            snapshots[leaving] = shelves
        }
        generation += 1
        let mine = generation
        loadedFor = .some(listener)
        chips = []
        let snapshot = listener.flatMap { snapshots.removeValue(forKey: $0) }
        state = snapshot.map { LoadState.success($0) } ?? .loading
        awaitingInitialHome = snapshot == nil
        continuation = nil
        pageFailed = false
        // Only what this load has published: a snapshot's shelves are stand-ins, each replaced in
        // place by its fresh copy as it lands, never a reason to drop that copy.
        seenTitles.removeAll()
        pagingMore = false
        // The snapshot's own Recents (or its lack of one) stands in for the skeleton.
        recentlyPlayedLoading = signedIn && !pureYouTube && snapshot == nil
        pendingShelves = 1 + supplementIds.count

        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                defer {
                    if self.generation == mine { self.awaitingInitialHome = false }
                    self.shelfRequestSettled(mine)
                }
                do {
                    let feed = try await catalog.home()
                    guard self.generation == mine else { return }
                    self.chips = feed.chips
                    self.continuation = feed.continuation
                    self.logSections(feed.shelves, first: true)
                    self.publish(feed.shelves)
                } catch {
                    guard self.generation == mine, self.state.value == nil else { return }
                    if error is CancellationError { return }
                    self.state = .error(BrowseErrorText.friendly(error))
                }
            }
            if signedIn && !pureYouTube {
                group.addTask { @MainActor in
                    let recent = try? await catalog.homeRecentlyPlayed()
                    guard self.generation == mine else { return }
                    self.recentlyPlayedLoading = false
                    if let recent { self.publish([recent], prepend: true) }
                }
            }
            for browseId in supplementIds {
                group.addTask { @MainActor in
                    defer { self.shelfRequestSettled(mine) }
                    guard let shelves = try? await catalog.homeSupplement(browseId: browseId),
                          self.generation == mine else { return }
                    self.publish(shelves)
                }
            }
        }
        // Every request has answered: a snapshot shelf the fresh page didn't carry goes, so the
        // page ends as a load from scratch would have. If nothing was published (every request
        // failed or came back empty, which leaves a load from scratch on its skeleton or an error),
        // the listener's own shelves stay up instead.
        if snapshot != nil, generation == mine, !seenTitles.isEmpty, let shelves = state.value {
            state = .success(shelves.filter { seenTitles.contains($0.feedKey) })
        }
    }

    /// Pull to refresh: re-fetches the core feed, Recents, and supplements without blanking the page.
    ///
    /// The fetch runs in a task of its own, as Android's runs in `viewModelScope`. SwiftUI cancels
    /// the task `refreshable` hands us while the pull is still in flight, so fetching on that one
    /// failed every time ("home failed: cancelled") and the spinner dropped with nothing refreshed.
    func refresh(_ catalog: BrowseCatalog, listener: String?, signedIn: Bool) async {
        await Task { await fetchRefresh(catalog, listener: listener, signedIn: signedIn) }.value
    }

    private enum RefreshOutcome: Sendable {
        case core(Result<HomeFeed, Error>)
        case recents(HomeShelf?)
        case supplement(String, [HomeShelf])
    }

    private func fetchRefresh(_ catalog: BrowseCatalog, listener: String?, signedIn: Bool) async {
        guard !refreshing else { return }
        refreshing = true
        awaitingInitialHome = false
        defer { refreshing = false }
        generation += 1
        let mine = generation
        loadedFor = .some(listener)
        pagingMore = false
        pageFailed = false
        pendingShelves = 0

        let preservedRecents = signedIn
            ? state.value?.first(where: { $0.feedKey == Self.recentsFeedKey })
            : nil

        var coreLanded = false
        var coreFailure: Error?
        var freshRecents: HomeShelf?
        var recentsFinished = !signedIn
        var landedSupplements: [String: [HomeShelf]] = [:]

        await withTaskGroup(of: RefreshOutcome.self) { group in
            group.addTask {
                do {
                    return .core(.success(try await catalog.home()))
                } catch {
                    if !(error is CancellationError) {
                        homeFeedLog.error("Home refresh core fetch failed: \(error.localizedDescription, privacy: .public)")
                    }
                    return .core(.failure(error))
                }
            }
            if signedIn && !pureYouTube {
                group.addTask {
                    do {
                        return .recents(try await catalog.homeRecentlyPlayed())
                    } catch {
                        if !(error is CancellationError) {
                            homeFeedLog.error("Home refresh recents fetch failed: \(error.localizedDescription, privacy: .public)")
                        }
                        return .recents(nil)
                    }
                }
            }
            for browseId in supplementIds {
                group.addTask {
                    do {
                        return .supplement(browseId, try await catalog.homeSupplement(browseId: browseId))
                    } catch {
                        if !(error is CancellationError) {
                            homeFeedLog.error("Home refresh supplement \(browseId, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                        }
                        return .supplement(browseId, [])
                    }
                }
            }

            for await outcome in group {
                guard generation == mine, loadedFor == .some(listener) else { continue }
                switch outcome {
                case .core(.success(let feed)):
                    coreLanded = true
                    if !feed.chips.isEmpty { chips = feed.chips }
                    continuation = feed.continuation
                    logSections(feed.shelves, first: true)
                    seenTitles.removeAll()
                    var rebuilt: [HomeShelf] = []
                    // Keep Recents anchored at index 0 while homeRecentlyPlayed finishes to avoid layout jump.
                    if signedIn, let recents = freshRecents ?? (recentsFinished ? nil : preservedRecents) {
                        seenTitles.insert(recents.feedKey)
                        rebuilt.append(recents)
                    }
                    for shelf in feed.shelves {
                        appendUniqueShelf(shelf, to: &rebuilt)
                    }
                    for browseId in supplementIds {
                        if let extra = landedSupplements[browseId] {
                            for shelf in extra {
                                appendUniqueShelf(shelf, to: &rebuilt)
                            }
                        }
                    }
                    if !rebuilt.isEmpty {
                        state = .success(rebuilt)
                    }
                case .core(.failure(let error)):
                    if !(error is CancellationError) {
                        coreFailure = error
                    }
                case .recents(let recent):
                    recentsFinished = true
                    if let recent {
                        freshRecents = recent
                        if coreLanded {
                            publish([recent], prepend: true)
                        } else if var existing = state.value {
                            existing.removeAll { $0.feedKey == recent.feedKey }
                            state = .success([recent] + existing)
                        }
                    } else if coreLanded, let existing = state.value {
                        // Drop stale Recents only after a successful empty history fetch if previously preserved.
                        state = .success(existing.filter { $0.feedKey != Self.recentsFeedKey })
                    }
                case .supplement(let browseId, let shelves):
                    landedSupplements[browseId] = shelves
                    if coreLanded {
                        publish(shelves)
                    }
                }
            }
        }

        guard generation == mine, loadedFor == .some(listener) else { return }
        if !coreLanded, state.value == nil, let coreFailure {
            state = .error(BrowseErrorText.friendly(coreFailure))
        }
    }

    /// The next page, as the list nears its end. A no-op while a page is in flight, once the feed
    /// is exhausted, or before the first page landed — `continuation` covers all three.
    func loadMore(_ catalog: BrowseCatalog) async {
        guard let token = continuation, !pagingMore, !refreshing else { return }
        let mine = generation
        pagingMore = true
        pageFailed = false
        defer { if generation == mine { pagingMore = false } }
        let feed: HomeFeed
        do {
            feed = try await catalog.moreHome(token: token)
        } catch {
            guard generation == mine else { return }
            // If a filter hid the last visible shelf, an automatic retry would never scroll away.
            pageFailed = true
            homeFeedLog.error("Home pagination failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard generation == mine else { return }
        logSections(feed.shelves, first: false)
        let existing = (state.value ?? []).filter { seenTitles.contains($0.feedKey) }
        var published = existing
        var added: [HomeShelf] = []
        for shelf in feed.shelves {
            guard let accepted = acceptShelf(shelf, against: published) else { continue }
            published.append(accepted)
            added.append(accepted)
        }
        // A page with nothing new means the feed has looped back on itself rather than run dry
        // with a token still attached: treat it as exhausted so scrolling can't spin here.
        continuation = added.isEmpty || feed.continuation == token ? nil : feed.continuation
        if !added.isEmpty { state = .success((state.value ?? []) + added) }
    }

    private func shelfRequestSettled(_ mine: Int) {
        guard generation == mine else { return }
        pendingShelves = max(0, pendingShelves - 1)
    }

    /// `publishHomeShelves`: appends unseen shelves; a prepended shelf (Recents) replaces any shelf
    /// of the same title, since YouTube's core home can carry a stale "Recently played" of its own.
    /// An unseen shelf whose title is already on the page is a snapshot's stand-in: it is replaced
    /// where it stands, so the core feed, the supplements and Recents can land in any order over a
    /// snapshot without one of them dropping or doubling another's shelves.
    private func publish(_ shelves: [HomeShelf], prepend: Bool = false) {
        var page = state.value ?? []
        if prepend {
            let clean = shelves.map(Self.dedupedItems)
            let replacing = Set(clean.map(\.feedKey))
            seenTitles.formUnion(replacing)
            state = .success(clean + page.filter { !replacing.contains($0.feedKey) })
            return
        }
        var published = page.filter { seenTitles.contains($0.feedKey) }
        var added: [HomeShelf] = []
        for shelf in shelves {
            guard let accepted = acceptShelf(shelf, against: published) else { continue }
            published.append(accepted)
            added.append(accepted)
        }
        guard !added.isEmpty else { return }
        for shelf in added {
            if let index = page.firstIndex(where: { $0.feedKey == shelf.feedKey }) {
                page[index] = shelf
            } else {
                page.append(shelf)
            }
        }
        state = .success(page)
    }

    private func appendUniqueShelf(_ shelf: HomeShelf, to target: inout [HomeShelf]) {
        guard let accepted = acceptShelf(shelf, against: target) else { return }
        target.append(accepted)
    }

    /// Drops duplicate items inside a shelf and skips shelves whose title or item set substantially
    /// overlaps one already accepted (e.g. `Albums & singles` vs `New albums & singles`), while
    /// never letting `Recents` suppress regular shelves.
    private func acceptShelf(_ shelf: HomeShelf, against existing: [HomeShelf]) -> HomeShelf? {
        let cleaned = Self.dedupedItems(shelf)
        guard !cleaned.items.isEmpty else { return nil }
        guard !seenTitles.contains(cleaned.feedKey) else { return nil }
        if category == nil && cleaned.feedKey != Self.recentsFeedKey && !pureYouTube {
            let candidateKeys = Set(cleaned.items.map(Self.itemKey))
            let candidateTopic = Self.canonicalShelfTopic(cleaned.title)
            let overlapsExisting = existing.contains { prior in
                guard prior.feedKey != Self.recentsFeedKey else { return false }
                let priorKeys = Set(prior.items.map(Self.itemKey))
                let overlap = candidateKeys.intersection(priorKeys).count
                guard overlap > 0 else { return false }
                let smaller = min(candidateKeys.count, priorKeys.count)
                if candidateTopic == Self.canonicalShelfTopic(prior.title), candidateTopic == "albums & singles" {
                    return true
                }
                return overlap * 2 >= smaller
            }
            if overlapsExisting {
                seenTitles.insert(cleaned.feedKey)
                return nil
            }
        }
        seenTitles.insert(cleaned.feedKey)
        return cleaned
    }

    private static func canonicalShelfTopic(_ title: String) -> String {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " and ", with: " & ")
        return lower.hasPrefix("new ") ? String(lower.dropFirst(4)) : lower
    }

    /// The section titles in the order YouTube sent them, to compare with YouTube Music's own Home.
    private func logSections(_ shelves: [HomeShelf], first: Bool) {
        guard !shelves.isEmpty else { return }
        let titles = shelves.enumerated().map { "\($0.offset + 1). \($0.element.title)" }.joined(separator: "; ")
        TrackLog.i("Recommendations", "\(first ? "YouTube Home" : "more YouTube Home sections") "
            + "(\(pureYouTube ? "Pure YouTube" : "with BitChord's picks")): \(titles)", about: nil)
    }

    private static func dedupedItems(_ shelf: HomeShelf) -> HomeShelf {
        var seen = Set<String>()
        var updated = shelf
        updated.items = shelf.items.filter { seen.insert(itemKey($0)).inserted }
        return updated
    }

    private static func itemKey(_ item: ShelfItem) -> String {
        if let videoId = item.videoId, !videoId.isEmpty { return "v:\(videoId)" }
        if let browseId = item.browseId, !browseId.isEmpty { return "b:\(browseId)" }
        return "t:\(item.title.lowercased())|\(item.subtitle.lowercased())"
    }
}

/// The editor and Home share the same shelf identities, localized titles and natural order.
@MainActor
struct HomeFeedSections {
    let rows: [HomeLayout.Section]
    let speedDialKey: String?
    let shelves: [HomeShelf]
    let shelfIndices: [String: Int]

    init(feed: HomeFeedModel, settings: AppSettings, editing: Bool = false) {
        let isHome = feed.category == nil
        // Pure YouTube: YouTube Music's sections only, in its order — no Recents, Top Picks, Find
        // Your Mood or video sections (the editor still lists everything).
        let pure = isHome && !editing && settings.pureYouTubeRecommendations
        let layout = isHome ? settings.homeLayout : HomeLayout()
        let source = feed.visibleShelves(hideRecents: (isHome && !editing && settings.hideRecents) || pure,
                                         hideVideos: settings.hideHomeVideos || pure)
        let dial = isHome && settings.homeSpeedDial ? source.first {
            !$0.items.isEmpty && ShelfLocalization.isSpeedDialSource($0.title)
        } : nil
        let dialKey = dial.map { HomeLayout.shelfKey($0.title) }
        speedDialKey = dialKey

        var byKey: [String: HomeShelf] = [:]
        var natural: [HomeLayout.Section] = []
        for shelf in source {
            let key = HomeLayout.shelfKey(shelf.title)
            guard byKey[key] == nil else { continue }
            byKey[key] = shelf
            let title = editing ? ShelfLocalization.title(shelf.title) : shelf.title
            natural.append(.init(key: key, title: title))
        }

        if isHome && !pure {
            if let dialKey { natural.removeAll { $0.key == dialKey } }
            if byKey[HomeLayout.recents] == nil, feed.recentlyPlayedLoading {
                natural.insert(.init(key: HomeLayout.recents, title: L10n.shelfRecents), at: 0)
            }
            // Place moods after the first available shelf. A missing Recents row cannot move it.
            let first = natural.firstIndex { $0.key != HomeLayout.recents || !settings.hideRecents }
            let moodIndex = first.map { $0 + 1 } ?? natural.count
            natural.insert(.init(key: HomeLayout.moods, title: BrowseStrings.findYourMood), at: moodIndex)
            natural.insert(.init(key: HomeLayout.topPicks, title: BrowseStrings.topPicksForYou), at: 0)
            if let dialKey { natural.insert(.init(key: dialKey, title: L10n.speedDial), at: 0) }
        }
        var ordered = layout.arranged(natural, editing: editing)
        if isHome {
            if !editing { ordered.removeAll { settings.homeSectionHiddenBySwitch($0.key) } }
            // A newly enabled Speed dial leads unless the listener already positioned that shelf.
            if let dialKey, !layout.sections.contains(where: { $0.key == dialKey }),
               let index = ordered.firstIndex(where: { $0.key == dialKey }), index > 0 {
                ordered.insert(ordered.remove(at: index), at: 0)
            }
        }
        rows = ordered
        var indices: [String: Int] = [:]
        var displayed: [HomeShelf] = []
        for row in ordered {
            if let shelf = byKey[row.key] {
                indices[row.key] = displayed.count
                displayed.append(shelf)
            }
        }
        shelfIndices = indices
        shelves = displayed
    }
}

extension AppSettings {
    /// The original Content Preferences switches remain in force when restoring the default order.
    func homeSectionHiddenBySwitch(_ key: String) -> Bool {
        switch key {
        case HomeLayout.topPicks: hideTopPicks
        case HomeLayout.recents: hideRecents
        case HomeLayout.moods: hideHomeMoods
        default: false
        }
    }

    func showHomeSection(_ key: String) {
        switch key {
        case HomeLayout.topPicks: hideTopPicks = false
        case HomeLayout.recents: hideRecents = false
        case HomeLayout.moods: hideHomeMoods = false
        default: break
        }
        if let index = homeLayout.sections.firstIndex(where: { $0.key == key && !$0.visible }) {
            homeLayout.sections[index].visible = true
        }
    }
}
