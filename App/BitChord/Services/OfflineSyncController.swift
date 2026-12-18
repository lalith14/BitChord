// Coordinates automatic offline downloads for liked songs and selected auto-synced playlists.

import BitChordCore
import Downloads
import Foundation
import InnerTube
import Observation
import os

private let syncLog = Logger(subsystem: "com.music.bitchord", category: "OfflineSync")

@MainActor
@Observable
final class OfflineSyncController {
    private(set) var isSyncing = false

    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var trackers: [ChangeTracker] = []
    @ObservationIgnored private var networkTask: Task<Void, Never>?
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var wasDownloadsAllowed = false

    init() {}

    func start(in app: AppModel) {
        stop()
        self.app = app
        wasDownloadsAllowed = app.settings.downloadsAllowed(on: app.network.status)

        trackers.append(ChangeTracker.track({ [settings = app.settings] in
            settings.keepLikedDownloaded
        }, initial: false) { [weak self] enabled in
            guard enabled else { return }
            self?.scheduleSync(includeLiked: true, includePlaylists: false, requireAllowedNetwork: false)
        })

        trackers.append(ChangeTracker.track({ [settings = app.settings] in
            SyncPlaylistTrigger(enabled: settings.autoSyncPlaylists, ids: settings.syncedPlaylistIds)
        }, initial: false) { [weak self] trigger in
            guard trigger.enabled, !trigger.ids.isEmpty else { return }
            self?.scheduleSync(includeLiked: false, includePlaylists: true, requireAllowedNetwork: false)
        })

        trackers.append(ChangeTracker.track({ [accounts = app.accounts] in
            accounts.listenerKey
        }, initial: false) { [weak self] key in
            guard key != nil else { return }
            self?.scheduleSync(includeLiked: true, includePlaylists: true, requireAllowedNetwork: true)
        })

        let network = app.network
        networkTask = Task { [weak self, weak app] in
            for await status in network.statusUpdates() {
                guard let self, let app, !Task.isCancelled else { break }
                let allowedNow = app.settings.downloadsAllowed(on: status)
                let regained = allowedNow && !self.wasDownloadsAllowed
                self.wasDownloadsAllowed = allowedNow
                if regained {
                    self.scheduleSync(includeLiked: true, includePlaylists: true, requireAllowedNetwork: true)
                }
            }
        }
    }

    /// Runs the startup pass once accounts and background downloads have attached off the first frame.
    func scheduleInitialSync() {
        scheduleSync(includeLiked: true, includePlaylists: true, requireAllowedNetwork: true)
    }

    func stop() {
        trackers.forEach { $0.cancel() }
        trackers.removeAll()
        networkTask?.cancel()
        networkTask = nil
        activeTask?.cancel()
        activeTask = nil
    }

    /// Immediately queues a newly liked song when "Keep liked songs downloaded" is turned on.
    func handleSongLiked(_ song: Song) {
        guard let app, app.settings.keepLikedDownloaded else { return }
        guard !app.downloadLibrary.satisfiesQuality(song.videoId, target: app.settings.downloadQuality) else { return }
        _ = app.downloads.download([song], as: nil)
    }

    /// Queues any missing songs from an already-fetched Liked Music slice (e.g. Library refresh).
    func enqueueLikedSongsIfEnabled(_ songs: [Song]) {
        guard let app, app.settings.keepLikedDownloaded, !songs.isEmpty, app.downloads.downloadsAllowed else { return }
        let quality = app.settings.downloadQuality
        let missing = songs.filter { !app.downloadLibrary.satisfiesQuality($0.videoId, target: quality) }
        guard !missing.isEmpty else { return }
        _ = app.downloads.download(missing, as: nil)
    }

    /// Syncs a playlist when its already-loaded tracks arrive (no duplicate network fetch).
    func enqueuePlaylistSongsIfEnabled(
        browseId: String,
        title: String,
        subtitle: String = "",
        artwork: String? = nil,
        songs: [Song]
    ) {
        guard let app,
              !songs.isEmpty,
              app.settings.autoSyncPlaylists,
              app.settings.isPlaylistSynced(browseId),
              app.downloads.downloadsAllowed else { return }
        let normalizedId = AppSettings.normalizedSyncedPlaylistId(browseId)
        guard !normalizedId.isEmpty else { return }
        let target = DownloadTarget(
            id: normalizedId,
            title: title.isEmpty ? L10n.playlist : title,
            subtitle: subtitle,
            thumbnailUrl: artwork,
            playlist: true
        )
        _ = app.downloads.download(songs.withArtwork(artwork), as: target)
    }

    /// Runs a full offline sync for enabled rules (triggered manually from Settings or after sign-in/Wi-Fi).
    func syncNow() async {
        await performSync(includeLiked: true, includePlaylists: true, requireAllowedNetwork: false, showNotice: true)
    }

    /// Syncs a specific playlist if auto-sync is enabled for it (e.g. right after adding tracks).
    func syncPlaylistIfEnabled(browseId: String, knownTitle: String? = nil, knownArtwork: String? = nil) async {
        guard let app else { return }
        let settings = app.settings
        guard settings.autoSyncPlaylists, settings.isPlaylistSynced(browseId), app.accounts.isSignedIn else { return }
        let normalizedId = AppSettings.normalizedSyncedPlaylistId(browseId)
        guard !normalizedId.isEmpty else { return }
        do {
            let outcome = try await syncSinglePlaylist(
                browseId: normalizedId,
                fallbackTitle: knownTitle,
                fallbackArtwork: knownArtwork,
                in: app
            )
            notifyBatchOutcome(outcome, in: app)
        } catch is CancellationError {
            return
        } catch {
            syncLog.error("Failed syncing playlist \(normalizedId, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func scheduleSync(includeLiked: Bool, includePlaylists: Bool, requireAllowedNetwork: Bool) {
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.performSync(
                includeLiked: includeLiked,
                includePlaylists: includePlaylists,
                requireAllowedNetwork: requireAllowedNetwork,
                showNotice: !requireAllowedNetwork
            )
        }
    }

    private func performSync(
        includeLiked: Bool,
        includePlaylists: Bool,
        requireAllowedNetwork: Bool,
        showNotice: Bool
    ) async {
        guard let app, app.accounts.isSignedIn else { return }
        let settings = app.settings
        let shouldSyncLiked = includeLiked && settings.keepLikedDownloaded
        let playlistIds = includePlaylists && settings.autoSyncPlaylists ? settings.syncedPlaylistIds : []
        guard shouldSyncLiked || !playlistIds.isEmpty else { return }
        if requireAllowedNetwork && !app.downloads.downloadsAllowed { return }

        isSyncing = true
        defer { isSyncing = false }

        var aggregate = DownloadRequestOutcome()
        var totalRequested = 0
        var failedToLoad = false

        if shouldSyncLiked {
            do {
                let liked = try await app.repository.completeListing(browseId: YTMusicRepository.likedMusicBrowseId)
                try Task.checkCancellation()
                let quality = settings.downloadQuality
                let missing = liked.songs.filter { !app.downloadLibrary.satisfiesQuality($0.videoId, target: quality) }
                if !missing.isEmpty {
                    let outcome = app.downloads.download(missing, as: nil)
                    aggregate.queued += outcome.queued
                    aggregate.alreadyQueued += outcome.alreadyQueued
                    aggregate.alreadyDownloaded += outcome.alreadyDownloaded
                    aggregate.waitingForWiFi = aggregate.waitingForWiFi || outcome.waitingForWiFi
                    totalRequested += outcome.queued + outcome.alreadyQueued
                }
            } catch is CancellationError {
                return
            } catch {
                failedToLoad = true
                syncLog.error("Failed syncing liked songs: \(error.localizedDescription, privacy: .public)")
            }
        }

        for browseId in playlistIds {
            guard !Task.isCancelled else { return }
            do {
                let outcome = try await syncSinglePlaylist(browseId: browseId, fallbackTitle: nil, fallbackArtwork: nil, in: app)
                aggregate.queued += outcome.queued
                aggregate.alreadyQueued += outcome.alreadyQueued
                aggregate.alreadyDownloaded += outcome.alreadyDownloaded
                aggregate.waitingForWiFi = aggregate.waitingForWiFi || outcome.waitingForWiFi
                totalRequested += outcome.queued + outcome.alreadyQueued
            } catch is CancellationError {
                return
            } catch {
                failedToLoad = true
                syncLog.error("Failed auto-syncing playlist \(browseId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }

        guard showNotice, !Task.isCancelled else { return }
        if failedToLoad {
            app.player.notice = QueueNotice(message: L10n.couldntLoadTracks, symbol: AppSymbol.error)
        } else if let line = DownloadNotice.make(for: aggregate, requested: totalRequested, queueHoldingForWiFi: false) {
            app.player.notice = QueueNotice(message: line.message, symbol: line.symbol)
        }
    }

    private func syncSinglePlaylist(
        browseId: String,
        fallbackTitle: String?,
        fallbackArtwork: String?,
        in app: AppModel
    ) async throws -> DownloadRequestOutcome {
        // A playlist can be deleted while this sync is waiting for another playlist or a page.
        func stillSelected() -> Bool {
            app.settings.autoSyncPlaylists && app.settings.isPlaylistSynced(browseId)
        }
        guard stillSelected() else { return DownloadRequestOutcome() }
        let fetched: YTMusicRepository.SongPage
        do {
            fetched = try await app.repository.completeListing(browseId: browseId)
            try Task.checkCancellation()
        } catch {
            guard stillSelected() else { return DownloadRequestOutcome() }
            if !(error is CancellationError) { syncLog.error("Could not load selected playlist: \(error.localizedDescription, privacy: .private)") }
            throw error
        }
        guard stillSelected(), !fetched.songs.isEmpty else { return DownloadRequestOutcome() }

        let storePlaylists = CollectionsStore.shared(for: app).playlists
        let knownMeta = storePlaylists.first {
            AppSettings.normalizedSyncedPlaylistId($0.browseId) == browseId
        }
        let target = DownloadTarget(
            id: browseId,
            title: fetched.header?.title ?? knownMeta?.title ?? fallbackTitle ?? L10n.playlist,
            subtitle: fetched.header?.subtitle ?? knownMeta?.subtitle ?? "",
            thumbnailUrl: fetched.header?.thumbnailUrl ?? knownMeta?.thumbnailUrl ?? fallbackArtwork,
            playlist: true
        )
        let stamped = fetched.songs.withArtwork(target.thumbnailUrl)
        return app.downloads.download(stamped, as: target)
    }

    private func notifyBatchOutcome(_ outcome: DownloadRequestOutcome, in app: AppModel) {
        guard outcome.queued > 0 else { return }
        if let line = DownloadNotice.make(for: outcome, requested: outcome.queued, queueHoldingForWiFi: false) {
            app.player.notice = QueueNotice(message: line.message, symbol: line.symbol)
        }
    }
}

private struct SyncPlaylistTrigger: Equatable {
    let enabled: Bool
    let ids: [String]
}
