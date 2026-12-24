import BitChordCore
import Foundation
import Integrations
import Playback
import PlaybackPolicy
import Replay
import StreamResolution
import UIKit
import WidgetKit

// What PlaybackService.kt did alongside playing: scrobbling, Discord presence, the Replay listening
// record, YouTube Music history pings and the widget. Each one listens to PlayerController.

/// Last.fm and ListenBrainz: "now playing", then a scrobble once enough of the track has played
/// (ScrobbleTracker's timing rules), persisting failed scrobbles in ``ScrobbleQueue`` to flush
/// once connectivity returns.
@MainActor
final class ScrobblingObserver: PlaybackEventObserver {
    private let settings: AppSettings
    private let lastFM: LastFMClient
    private let listenBrainz: ListenBrainzClient
    private let tracker: ScrobbleTracker
    private let queue: ScrobbleQueue
    private let gate: ScrobbleGate
    private let network: (any NetworkStatusProviding)?
    private var networkTask: Task<Void, Never>?
    private var startedAtMs: Int64 = 0
    private var pendingStart: (song: Song, durationMs: Int64)?
    private var currentDurationMs: Int64 = 0
    private var armedDurationTrackID: String?

    init(
        settings: AppSettings,
        session: URLSession = BitChordHTTP.session,
        network: (any NetworkStatusProviding)? = nil,
        queue: ScrobbleQueue = ScrobbleQueue()
    ) {
        self.settings = settings
        let lastFM = LastFMClient(configuration: LastFMConfiguration.resolved(settings: settings), session: session)
        let listenBrainz = ListenBrainzClient(session: session)
        self.lastFM = lastFM
        self.listenBrainz = listenBrainz
        self.queue = queue
        self.network = network
        // The submitters read the switches at the moment they fire, so turning scrobbling off takes
        // effect on the track already playing.
        let gate = ScrobbleGate(settings: settings)
        self.gate = gate
        tracker = ScrobbleTracker(
            configuration: Self.configuration(settings),
            nowPlaying: { event in
                let state = await gate.snapshot()
                guard state.lastFMNowPlaying else { return }
                await lastFM.updateConfiguration(state.lastFMConfiguration)
                do {
                    try await lastFM.updateNowPlaying(
                        artist: event.artist,
                        track: event.title,
                        album: event.album,
                        durationSeconds: event.durationSeconds
                    )
                } catch {
                    TrackLog.w("Scrobbling", "Last.fm now-playing failed", error: error)
                }
            },
            scrobble: { event in
                let state = await gate.snapshot()
                guard state.lastFMScrobble else { return }
                await lastFM.updateConfiguration(state.lastFMConfiguration)
                let outcome = await lastFM.scrobbleOutcome(
                    artist: event.artist,
                    track: event.title,
                    timestamp: event.timestamp,
                    album: event.album,
                    durationSeconds: event.durationSeconds
                )
                switch outcome {
                case .sent:
                    await queue.flush(
                        lastFM: lastFM,
                        canSendLastFM: state.lastFMScrobble,
                        listenBrainz: listenBrainz,
                        listenBrainzToken: state.listenBrainzToken,
                        canSendListenBrainz: state.listenBrainzScrobble
                    )
                case .retryLater:
                    await queue.enqueue(
                        PendingScrobble(
                            service: .lastFM,
                            artist: event.artist,
                            title: event.title,
                            album: event.album,
                            durationSeconds: event.durationSeconds,
                            timestamp: event.timestamp
                        )
                    )
                case .rejectedPermanent:
                    TrackLog.w("Scrobbling", "Last.fm scrobble rejected permanently for '\(event.title)'")
                }
            }
        )

        Task {
            await Self.flushPending(queue: queue, gate: gate, lastFM: lastFM, listenBrainz: listenBrainz)
        }
        if let network {
            networkTask = Task {
                for await status in network.statusUpdates() where status.isOnline {
                    await Self.flushPending(queue: queue, gate: gate, lastFM: lastFM, listenBrainz: listenBrainz)
                }
            }
        }
    }

    deinit {
        networkTask?.cancel()
    }

    private static func flushPending(
        queue: ScrobbleQueue,
        gate: ScrobbleGate,
        lastFM: LastFMClient,
        listenBrainz: ListenBrainzClient
    ) async {
        let count = await queue.pendingCount()
        guard count > 0 else { return }
        let state = await gate.snapshot()
        if state.lastFMScrobble {
            await lastFM.updateConfiguration(state.lastFMConfiguration)
        }
        _ = await queue.flush(
            lastFM: lastFM,
            canSendLastFM: state.lastFMScrobble,
            listenBrainz: listenBrainz,
            listenBrainzToken: state.listenBrainzToken,
            canSendListenBrainz: state.listenBrainzScrobble
        )
    }

    private static func configuration(_ settings: AppSettings) -> ScrobbleTracker.Configuration {
        ScrobbleTracker.Configuration(
            minDurationSeconds: settings.scrobbleMinDuration,
            delayPercent: Double(settings.scrobbleDelayPercent),
            maxDelaySeconds: settings.scrobbleDelaySeconds,
            useNowPlaying: settings.lastfmNowPlaying,
            usePrimaryArtistOnly: settings.lastfmPrimaryArtistOnly
        )
    }

    private var anyEnabled: Bool {
        (settings.lastfmEnabled && !settings.lastfmSessionKey.isEmpty) || (settings.listenBrainzEnabled && !settings.listenBrainzToken.isEmpty)
    }

    func playback(didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool, previousPositionMs: Int64) {
        let tracker = self.tracker
        let configuration = Self.configuration(settings)
        // A finished listen only when the track was listened to the end (an advance, a repeat, a
        // crossfade at its end): a skip is not a listen (Android `if (prevSong != null && ended …)`).
        if let previous, previousListened, anyEnabled, settings.listenBrainzEnabled {
            submitListenBrainzFinished(previous, endMs: previousPositionMs)
        }
        pendingStart = nil
        let initialDurationMs = durationMs > 0 ? durationMs : ScrobbleTiming.parseDurationMs(song.durationText)
        currentDurationMs = initialDurationMs
        armedDurationTrackID = initialDurationMs > 0 ? song.queueEntryId : nil
        guard anyEnabled else { return }
        startedAtMs = Int64(Date().timeIntervalSince1970 * 1_000)
        Task { await tracker.updateConfiguration(configuration) }
        let lastFM = self.lastFM
        let resolved = LastFMConfiguration.resolved(settings: settings)
        Task { await lastFM.updateConfiguration(resolved) }
        if network?.status.isOnline != false {
            let queue = self.queue
            let gate = self.gate
            let listenBrainz = self.listenBrainz
            Task { await Self.flushPending(queue: queue, gate: gate, lastFM: lastFM, listenBrainz: listenBrainz) }
        }
        if isPlaying {
            Task { await tracker.noteStarted(song: song, durationMs: initialDurationMs > 0 ? initialDurationMs : nil) }
            submitListenBrainzPlayingNow(song)
        } else {
            pendingStart = (song, initialDurationMs)
        }
    }

    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64) {
        if durationMs > currentDurationMs { currentDurationMs = durationMs }
        guard anyEnabled else { return }
        let tracker = self.tracker
        if isPlaying, let pending = pendingStart, pending.song.videoId == song.videoId {
            pendingStart = nil
            let effectiveDurationMs = durationMs > 0 ? durationMs : pending.durationMs
            if effectiveDurationMs > currentDurationMs { currentDurationMs = effectiveDurationMs }
            if effectiveDurationMs > 0 { armedDurationTrackID = song.queueEntryId }
            // The listen starts when it's heard, not when the row was restored paused (Android
            // stamps listenBrainzStartMs on the first play too).
            startedAtMs = Int64(Date().timeIntervalSince1970 * 1_000)
            Task { await tracker.noteStarted(song: song, durationMs: effectiveDurationMs > 0 ? effectiveDurationMs : nil) }
            submitListenBrainzPlayingNow(song)
            return
        }
        let needsDurationArm = durationMs > 0 && armedDurationTrackID != song.queueEntryId
        if needsDurationArm { armedDurationTrackID = song.queueEntryId }
        Task {
            await tracker.notePlayingChanged(isPlaying: isPlaying, song: song, durationMs: durationMs > 0 ? durationMs : nil)
            if needsDurationArm {
                await tracker.updateDurationIfUnknown(
                    song: song,
                    durationMs: durationMs,
                    isPlaying: isPlaying,
                    positionMs: positionMs
                )
            }
        }
    }

    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {
        if durationMs > currentDurationMs { currentDurationMs = durationMs }
        guard anyEnabled, pendingStart == nil, durationMs > 0, armedDurationTrackID != song.queueEntryId else { return }
        armedDurationTrackID = song.queueEntryId
        let tracker = self.tracker
        Task {
            await tracker.updateDurationIfUnknown(
                song: song,
                durationMs: durationMs,
                isPlaying: isPlaying,
                positionMs: positionMs
            )
        }
    }

    func playbackDidStop() {
        pendingStart = nil
        currentDurationMs = 0
        armedDurationTrackID = nil
        let tracker = self.tracker
        Task { await tracker.noteStopped() }
    }

    private func submitListenBrainzPlayingNow(_ song: Song) {
        guard settings.listenBrainzEnabled, !settings.listenBrainzToken.isEmpty else { return }
        let token = settings.listenBrainzToken
        let primary = settings.listenBrainzPrimaryArtistOnly
        let client = listenBrainz
        Task { await client.submitPlayingNow(token: token, song: song, positionMs: 0, primaryArtistOnly: primary) }
    }

    private func submitListenBrainzFinished(_ song: Song, endMs: Int64) {
        guard !settings.listenBrainzToken.isEmpty, !song.title.isEmpty else { return }
        let token = settings.listenBrainzToken
        let primary = settings.listenBrainzPrimaryArtistOnly
        let client = listenBrainz
        let queue = self.queue
        let gate = self.gate
        let lastFM = self.lastFM
        let start = startedAtMs
        let end = start + max(endMs, 0)
        let parsedDuration = ScrobbleTiming.parseDurationSeconds(song.durationText)
        let decodedDuration = currentDurationMs > 0 ? Int(currentDurationMs / 1_000) : 0
        let resolvedDuration = parsedDuration > 0 ? parsedDuration : decodedDuration
        let durationSeconds = resolvedDuration > 0 ? resolvedDuration : nil
        let timestamp = max(start / 1_000, Int64(Date().timeIntervalSince1970) - 60)
        Task {
            let outcome = await client.submitFinishedOutcome(
                token: token, song: song, startMs: start, endMs: end, primaryArtistOnly: primary
            )
            switch outcome {
            case .sent:
                await Self.flushPending(queue: queue, gate: gate, lastFM: lastFM, listenBrainz: client)
            case .retryLater:
                await queue.enqueue(
                    PendingScrobble(
                        service: .listenBrainz,
                        artist: song.artist,
                        title: song.title,
                        album: song.albumName,
                        durationSeconds: durationSeconds,
                        timestamp: timestamp,
                        startMs: start,
                        endMs: end,
                        primaryArtistOnly: primary
                    )
                )
            case .rejectedPermanent:
                TrackLog.w("Scrobbling", "ListenBrainz rejected scrobble permanently for '\(song.title)'")
            }
        }
    }
}

/// The scrobbling switches, read on the main actor from the submitters' background closures.
private final class ScrobbleGate: Sendable {
    struct State: Sendable {
        var lastFMNowPlaying: Bool
        var lastFMScrobble: Bool
        var lastFMConfiguration: LastFMConfiguration
        var listenBrainzScrobble: Bool
        var listenBrainzToken: String
    }

    private let settings: AppSettings

    init(settings: AppSettings) {
        self.settings = settings
    }

    func snapshot() async -> State {
        await MainActor.run {
            let signedIn = settings.lastfmEnabled && !settings.lastfmSessionKey.isEmpty
            let listenBrainzActive = settings.listenBrainzEnabled && !settings.listenBrainzToken.isEmpty
            return State(
                lastFMNowPlaying: signedIn && settings.lastfmNowPlaying,
                lastFMScrobble: signedIn && settings.lastfmScrobbleEnabled,
                lastFMConfiguration: LastFMConfiguration.resolved(settings: settings),
                listenBrainzScrobble: listenBrainzActive,
                listenBrainzToken: settings.listenBrainzToken
            )
        }
    }
}

/// Discord Rich Presence while playing (only while audio keeps the app alive: iOS suspends the
/// gateway socket otherwise, PORTING.md §4).
@MainActor
final class DiscordPresenceObserver: PlaybackEventObserver {
    private let settings: AppSettings
    private var client: DiscordPresenceClient?
    private var clientToken: String?
    private let speed: () -> Float
    /// What the decoder measured for a track, once it has; nil while the figures on hand would be
    /// another track's (Android's `NerdStats.current`).
    private let stats: (Song) -> PlaybackStats?

    init(settings: AppSettings, speed: @escaping () -> Float, stats: @escaping (Song) -> PlaybackStats?) {
        self.settings = settings
        self.speed = speed
        self.stats = stats
    }

    private func activeClient() -> DiscordPresenceClient? {
        guard settings.discordRpcEnabled, !settings.discordToken.isEmpty else {
            if let client {
                Task { await client.clear(); await client.close() }
                self.client = nil
                clientToken = nil
            }
            return nil
        }
        if client == nil || clientToken != settings.discordToken {
            client = DiscordPresenceClient(token: settings.discordToken)
            clientToken = settings.discordToken
        }
        return client
    }

    /// The sleeve's hover line: a premium format, when "Show audio quality" is on (Android
    /// `discordAudioQualityLine(NerdStats.current.value)` behind the same switch).
    private func qualityLine(for song: Song) -> String? {
        DiscordCard.audioQualityLine(stats(song), enabled: settings.discordShowAudioQuality)
    }

    private func options(for song: Song) -> DiscordPresenceOptions {
        DiscordPresenceOptions(
            useDetails: settings.discordUseDetails,
            status: settings.discordStatus,
            button1Text: settings.discordButton1Text,
            button1Visible: settings.discordButton1Visible,
            button2Text: settings.discordButton2Text,
            button2Visible: settings.discordButton2Visible,
            activityType: settings.discordActivityType,
            activityName: settings.discordActivityName,
            audioQuality: qualityLine(for: song)
        )
    }

    /// The track (under which token) the card was last set for, so a progress tick can tell that
    /// Discord was switched on, or signed into, mid-song and publish then rather than at the next
    /// track change.
    private var publishedKey: String?
    /// The quality line that card carried, so a stats sample arriving after the track started (or
    /// the switch being flipped) can send it again — but only when the line actually differs, since
    /// Discord rate-limits presence updates (Android re-pushes on a changed line alone).
    private var publishedLine: String?

    private func publish(_ song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {
        guard let client = activeClient() else {
            publishedKey = nil
            publishedLine = nil
            return
        }
        let options = self.options(for: song)
        publishedKey = isPlaying ? "\(clientToken ?? "")\u{1F}\(song.videoId)" : nil
        publishedLine = isPlaying ? options.audioQuality : nil
        let rate = Double(speed())
        Task {
            if isPlaying {
                await client.updateSong(song, currentPositionMs: positionMs, durationMs: durationMs, playbackSpeed: rate, options: options)
            } else {
                await client.clear()
            }
        }
    }

    func playback(didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool, previousPositionMs: Int64) {
        publish(song, positionMs: 0, durationMs: durationMs, isPlaying: isPlaying)
    }

    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64) {
        publish(song, positionMs: positionMs, durationMs: durationMs, isPlaying: isPlaying)
    }

    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {
        // Cheap on every tick: only a card that isn't up for this track under this token, or whose
        // quality line has changed since it went out, is sent.
        guard isPlaying, settings.discordRpcEnabled, !settings.discordToken.isEmpty,
              publishedKey != "\(settings.discordToken)\u{1F}\(song.videoId)"
                || publishedLine != qualityLine(for: song) else { return }
        publish(song, positionMs: positionMs, durationMs: durationMs, isPlaying: true)
    }

    func playbackDidStop() {
        publishedKey = nil
        publishedLine = nil
        guard let client else { return }
        Task { await client.clear() }
    }
}

/// The device's own listening record behind Replay.
@MainActor
final class ReplayObserver: PlaybackEventObserver {
    private let recorder: ReplayListeningRecorder
    private let enrichment: ReplayEnrichment

    init(recorder: ReplayListeningRecorder, enrichment: ReplayEnrichment) {
        self.recorder = recorder
        self.enrichment = enrichment
    }

    /// One tick, with whatever the lookups have found about the track, and the artists it
    /// queued looked up in the background.
    private func sample(_ song: Song, durationMs: Int64) {
        recorder.onSample(enrichment.enriched(song), durationMs: durationMs)
        enrichment.drainArtistsIfNeeded()
    }

    func playback(didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool, previousPositionMs: Int64) {
        // Anchors the new track; the next sample starts counting it.
        if isPlaying { sample(song, durationMs: durationMs) } else { recorder.onStopped() }
    }

    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {
        if isPlaying { sample(song, durationMs: durationMs) }
    }

    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64) {
        if isPlaying { sample(song, durationMs: durationMs) } else { recorder.onStopped() }
    }

    func playbackDidStop() { recorder.onStopped() }
}

/// Registers plays with YouTube Music so they show up in the account's history (Android's
/// PlaybackTracker). The tracker does nothing while signed out.
@MainActor
final class YouTubeHistoryObserver: PlaybackEventObserver {
    private let tracker: PlaybackHistoryTracker
    /// The YouTube song an add-on song stands for (searched on YouTube), so its plays count in
    /// the account's history too; nil when there is none.
    private let match: @Sendable (Song) async -> String?
    /// The YouTube id plays are reported under: the song's own, or its match.
    private var current: String?
    /// The queue song `current` stands for (an add-on song's own key differs from its match).
    private var currentSong: String?
    private var matches: [String: String] = [:]
    private var playing = false
    private var lastPositionSeconds = 0

    init(tracker: PlaybackHistoryTracker, match: @escaping @Sendable (Song) async -> String? = { _ in nil }) {
        self.tracker = tracker
        self.match = match
    }

    private static func isCatalogue(_ song: Song) -> Bool {
        YouTubeVideoIdShape.isValid(song.videoId) && song.localUri == nil
    }

    func playback(didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool, previousPositionMs: Int64) {
        let tracker = self.tracker
        let seconds = Int(previousPositionMs / 1_000)
        let hadPrevious = current != nil
        currentSong = song.videoId
        playing = isPlaying
        if Self.isCatalogue(song) {
            current = song.videoId
        } else if let known = matches[song.videoId] {
            current = known
        } else {
            current = nil
            if song.localUri != nil || song.videoId.hasPrefix("file:") || song.videoId.hasPrefix("ipod-library:")
                || song.videoId.hasPrefix("content:") || song.videoId.hasPrefix("local:") {
                TrackLog.i("History", "not added to your YouTube history: '\(song.title)' is a file on this phone",
                           about: song.videoId)
            } else {
                lookUpMatch(for: song)
            }
        }
        lastPositionSeconds = 0
        let videoId = current
        Task {
            if hadPrevious {
                if previousListened {
                    await tracker.onPlaybackFinished(positionSeconds: seconds)
                } else {
                    await tracker.onTrackChanged(positionSeconds: seconds)
                }
            }
            if isPlaying, let videoId { await tracker.onPlaying(videoId) }
        }
    }

    /// Finds an add-on song's YouTube match, then reports the play under it if the song is still
    /// the one playing.
    private func lookUpMatch(for song: Song) {
        let match = self.match
        let tracker = self.tracker
        Task { @MainActor [weak self] in
            guard let videoId = await match(song) else {
                TrackLog.i("History", "not added to your YouTube history: no close YouTube match for '\(song.title)'",
                           about: song.videoId)
                return
            }
            guard let self else { return }
            self.matches[song.videoId] = videoId
            guard self.currentSong == song.videoId, self.current == nil else { return }
            self.current = videoId
            if self.playing { await tracker.onPlaying(videoId) }
        }
    }

    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64) {
        if currentSong == song.videoId { playing = isPlaying }
        guard isPlaying, let videoId = current, currentSong == song.videoId else { return }
        let tracker = self.tracker
        Task { await tracker.onPlaying(videoId) }
    }

    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {
        guard let videoId = current, currentSong == song.videoId else { return }
        lastPositionSeconds = Int(positionMs / 1_000)
        guard isPlaying else { return }
        let tracker = self.tracker
        let seconds = lastPositionSeconds
        Task { await tracker.onProgress(videoId: videoId, positionSeconds: seconds) }
    }

    /// The queue was cleared: no transition will close the last play out (Android's `onDestroy`).
    func playbackDidStop() {
        guard current != nil else { return }
        current = nil
        let tracker = self.tracker
        let seconds = lastPositionSeconds
        Task { await tracker.onPlaybackFinished(positionSeconds: seconds) }
    }
}

/// YouTube's 11-character video id shape, so device files and source tracks are never pinged.
enum YouTubeVideoIdShape {
    static func isValid(_ id: String) -> Bool {
        id.count == 11 && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }
}

/// Writes ``NowPlayingSnapshot`` for the widget and asks WidgetKit to redraw.
@MainActor
final class WidgetSnapshotObserver: PlaybackEventObserver {
    private weak var player: PlayerController?
    private let defaults: UserDefaults?
    private let reloadsWidgets: Bool
    private var lastArtworkURL: String?
    private var savedArtworkURL: String?
    /// Whether the shared folder opens, asked once a launch: signing decides it, so it can't change
    /// while the app runs. Without it no widget can read a word of this, so none is redrawn and no
    /// cover is made for them.
    private lazy var sharedFolderOpens = NowPlayingSnapshot.containerURL != nil
    private var saidFolderIsBlocked = false
    private(set) var lastWritten: NowPlayingSnapshot?
    private var queueShapeTracker: ChangeTracker?
    private var pipelineStatusTracker: ChangeTracker?
    private var pendingReloadTask: Task<Void, Never>?
    /// Gates snapshot writes until playback has actually started in the current session.
    var shouldPublish: () -> Bool = { true }
    var onSnapshotUpdated: ((NowPlayingSnapshot?, _ hasVerifiedArtwork: Bool, _ artworkJustSaved: Bool) -> Void)?

    init(player: PlayerController, defaults: UserDefaults? = NowPlayingSnapshot.sharedDefaults, reloadsWidgets: Bool = true) {
        self.player = player
        self.defaults = defaults
        self.reloadsWidgets = reloadsWidgets
        // Shuffle, repeat and the ends of the queue change the widget's face (the 4x1's Shuffle,
        // which buttons are dimmed) but aren't playback events, so they are watched here.
        queueShapeTracker = ChangeTracker.track({ [weak player] in QueueShape(player) }, initial: false) { [weak self] _ in
            guard let self, self.player?.currentSong != nil else { return }
            self.write()
        }
        pipelineStatusTracker = ChangeTracker.track({ [weak player] in player?.pipelineStatus }, initial: false) { [weak self] _ in
            guard let self else { return }
            self.write()
        }
    }

    /// The parts of the queue the widget draws besides the song.
    private struct QueueShape: Equatable {
        var shuffle = false
        var repeatMode = ""
        var hasNext = false
        var hasPrevious = false

        @MainActor
        init(_ player: PlayerController?) {
            guard let player else { return }
            shuffle = player.shuffleEnabled
            repeatMode = "\(player.repeatMode)"
            hasNext = player.hasNext
            hasPrevious = player.hasPrevious
        }
    }

    /// The snapshot for what `player` is doing now; nil with nothing current.
    static func snapshot(
        of player: PlayerController,
        playing: Bool? = nil,
        now: Date = Date(),
        positionMsOverride: Int64? = nil,
        durationMsOverride: Int64? = nil
    ) -> NowPlayingSnapshot? {
        guard let song = player.currentSong else { return nil }
        let repeatMode: String = switch player.repeatMode {
        case .off: "OFF"
        case .all: "ALL"
        case .one: "ONE"
        }
        let route = AudioOutputStatus.shared.current
        let outputName = (route.routeKind == .phone || route.deviceName == "System default")
            ? "Phone speaker"
            : route.deviceName
        let (statusString, statusMessage): (String, String?) = switch player.pipelineStatus {
        case .idle: ("idle", nil)
        case .resolving: ("resolving", "Loading track…")
        case .buffering: ("buffering", "Buffering…")
        case .playing: ("playing", nil)
        case .paused: ("paused", nil)
        case .ended: ("ended", nil)
        case .failed(let message): ("failed", message.isEmpty ? "Track unavailable" : message)
        }
        let effectiveDurationMs = durationMsOverride ?? Int64(max(player.duration, 0) * 1_000)
        let effectivePositionMs = positionMsOverride ?? Int64(max(player.position, 0) * 1_000)
        return NowPlayingSnapshot(
            videoId: song.videoId,
            title: song.title,
            artist: song.artist,
            albumName: song.albumName,
            artworkURL: song.artworkAt(ArtworkSize.player),
            artworkFileName: nil,
            isPlaying: playing ?? player.playWhenReady,
            isLiked: player.likeStatus(of: song) == .like,
            shuffleEnabled: player.shuffleEnabled,
            repeatMode: repeatMode,
            hasNext: player.hasNext,
            hasPrevious: player.hasPrevious,
            positionMs: effectivePositionMs,
            durationMs: effectiveDurationMs,
            updatedAt: now,
            outputName: outputName,
            playbackStatus: statusString,
            statusMessage: statusMessage,
            isExplicit: song.isExplicit,
            qualityLabel: qualityLabel(PlayerQuality.snapshot(player: player))
        )
    }

    /// The tag the Live Activity shows for the measured stream: only a result worth naming, never a
    /// guess ("Upgrading quality" is the player's to show, not a lock-screen tag).
    static func qualityLabel(_ stats: NerdStats.Snapshot?) -> String? {
        guard let stats else { return nil }
        if stats.isDolbyAtmos { return "Dolby Atmos" }
        if stats.isLossless { return stats.isHiRes ? "Hi-Res Lossless" : "Lossless" }
        return nil
    }

    func write(playing: Bool? = nil, positionMsOverride: Int64? = nil, durationMsOverride: Int64? = nil) {
        guard let player else { return }
        guard shouldPublish() else {
            if lastWritten != nil || NowPlayingSnapshot.load(from: defaults) != nil {
                clearSnapshot(reloadWidgets: true)
            }
            return
        }
        guard var snapshot = Self.snapshot(
            of: player,
            playing: playing,
            positionMsOverride: positionMsOverride,
            durationMsOverride: durationMsOverride
        ) else {
            clearSnapshot(reloadWidgets: true)
            return
        }
        let artworkChanged: Bool
        if snapshot.artworkURL == lastArtworkURL, let previous = lastWritten?.artworkFileName {
            snapshot.artworkFileName = previous
            artworkChanged = false
        } else {
            artworkChanged = snapshot.artworkURL != nil
            // Keep the previous cover file active during the async fetch so WidgetKit never flashes placeholder grey.
            if artworkChanged, let previous = lastWritten?.artworkFileName {
                snapshot.artworkFileName = previous
            }
            saveArtwork(snapshot.artworkURL)
        }
        snapshot.save(to: defaults)
        let changedVisibly = lastWritten.map { !$0.sameFace(as: snapshot) } ?? true
        lastWritten = snapshot
        if changedVisibly || artworkChanged {
            onSnapshotUpdated?(snapshot, verifiedArtwork(for: snapshot), false)
        }
        if changedVisibly {
            if artworkChanged {
                // Coalesce so artwork download can complete into ONE timeline reload instead of two back-to-back calls.
                scheduleReload()
            } else {
                reloadImmediately()
            }
        }
    }

    /// Clears any published widget snapshot and artwork so widgets return to their idle state.
    func clearSnapshot(reloadWidgets: Bool = true) {
        pendingReloadTask?.cancel()
        pendingReloadTask = nil
        NowPlayingSnapshot.clear(from: defaults)
        if reloadsWidgets {
            NowPlayingSnapshot.clearArtwork()
        }
        lastArtworkURL = nil
        savedArtworkURL = nil
        lastWritten = nil
        onSnapshotUpdated?(nil, false, false)
        if reloadWidgets {
            reloadImmediately()
        }
    }

    /// Forces an immediate widget write + timeline reload (used on backgrounding / manual refresh).
    func flushReload() {
        guard shouldPublish() else {
            clearSnapshot(reloadWidgets: true)
            return
        }
        write()
        reloadImmediately()
    }

    private func scheduleReload() {
        guard reloadsWidgets, sharedFolderOpens else { return }
        pendingReloadTask?.cancel()
        pendingReloadTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(350))
            } catch {
                return
            }
            guard let self else { return }
            self.pendingReloadTask = nil
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    private func reloadImmediately() {
        guard reloadsWidgets, sharedFolderOpens else { return }
        pendingReloadTask?.cancel()
        pendingReloadTask = nil
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Copies the cover into the App Group, then writes the snapshot again pointing at it.
    private func saveArtwork(_ raw: String?) {
        lastArtworkURL = raw
        let videoId = lastWritten?.videoId
        guard let raw, let url = URL(string: raw), sharedFolderOpens, let container = NowPlayingSnapshot.containerURL else {
            savedArtworkURL = nil
            if raw != nil, !sharedFolderOpens, !saidFolderIsBlocked {
                saidFolderIsBlocked = true
                TrackLog.w("Widgets", "cover not saved for the Home Screen widgets: the shared folder "
                    + "\(SharedConstants.appGroup) can't be opened (a signer may have blocked it), so "
                    + "widgets aren't tried again until the app is next started; the Live Activity gets a small copy "
                    + "inside its update instead", about: videoId)
            }
            return
        }
        Task { [weak self] in
            guard let image = await ArtworkImageCache.shared.image(for: url),
                  let data = Self.encodedWidgetArtworkData(from: image) else {
                TrackLog.w("Widgets", "cover not saved for the Live Activity and widgets: it didn't download", about: videoId)
                return
            }
            // Checked before the file is touched: after a quick skip an older cover can arrive
            // after the newer one, and must not overwrite the single shared file under it.
            guard let self, self.shouldPublish(), self.lastArtworkURL == raw, var snapshot = self.lastWritten else { return }
            let file = container.appending(path: NowPlayingSnapshot.artworkFileName)
            guard (try? data.write(to: file, options: .atomic)) != nil else {
                TrackLog.w("Widgets", "cover not saved for the Live Activity and widgets: writing it to the shared "
                    + "folder \(SharedConstants.appGroup) failed", about: snapshot.videoId)
                return
            }
            TrackLog.d("Widgets", "cover saved for the Live Activity and widgets: \(data.count / 1_024) KB in "
                + "\(SharedConstants.appGroup)", about: snapshot.videoId)
            self.savedArtworkURL = raw
            snapshot.artworkFileName = NowPlayingSnapshot.artworkFileName
            snapshot.save(to: self.defaults)
            self.lastWritten = snapshot
            self.onSnapshotUpdated?(snapshot, true, true)
            self.reloadImmediately()
            self.preloadNextArtwork()
        }
    }

    private static func encodedWidgetArtworkData(from image: UIImage, maxPixels: CGFloat = 600) -> Data? {
        let w = image.size.width * image.scale
        let h = image.size.height * image.scale
        let longest = max(w, h)
        let sized: UIImage
        if longest > maxPixels, w > 0, h > 0 {
            let ratio = maxPixels / longest
            let target = CGSize(width: (w * ratio).rounded(), height: (h * ratio).rounded())
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            format.preferredRange = .standard
            sized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: target))
            }
        } else {
            sized = image
        }
        return sized.jpegData(compressionQuality: 0.88)
    }

    /// Pre-warms the next queued track's full-res cover into ArtworkImageCache so skips switch seamlessly.
    private func preloadNextArtwork() {
        guard let player, player.songs.indices.contains(player.currentIndex + 1) else { return }
        let nextSong = player.songs[player.currentIndex + 1]
        guard let raw = nextSong.artworkAt(ArtworkSize.player), let nextURL = URL(string: raw) else { return }
        Task(priority: .utility) {
            _ = await ArtworkImageCache.shared.image(for: nextURL)
        }
    }

    func playback(didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool, previousPositionMs: Int64) {
        // When skipping to a new track, engine.position can briefly carry the outgoing item's end position until the first checkpoint arrives.
        let resetPosition: Int64? = (previous != nil && previous?.videoId != song.videoId) ? 0 : nil
        write(playing: isPlaying, positionMsOverride: resetPosition, durationMsOverride: durationMs > 0 ? durationMs : nil)
    }

    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64) {
        write(playing: isPlaying)
    }

    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {
        guard shouldPublish() else { return }
        let now = Date()
        guard let player, var snapshot = Self.snapshot(
            of: player,
            playing: isPlaying,
            now: now,
            positionMsOverride: positionMs,
            durationMsOverride: durationMs > 0 ? durationMs : nil
        ) else { return }
        snapshot.artworkFileName = lastWritten?.artworkFileName
        let jumped: Bool = {
            guard let prev = lastWritten, prev.videoId == snapshot.videoId else { return true }
            let elapsed = prev.isPlaying ? max(0, now.timeIntervalSince(prev.updatedAt)) : 0
            let expectedMs = min(prev.durationMs, max(0, prev.positionMs + Int64(elapsed * 1_000)))
            return abs(expectedMs - positionMs) > 1_500 || prev.isPlaying != snapshot.isPlaying
        }()
        // The widget counts on by itself from the last one saved: the same song playing on needs
        // no writing to the shared file every five seconds.
        if !jumped, let prev = lastWritten, prev.sameFace(as: snapshot),
           prev.durationMs == snapshot.durationMs, prev.qualityLabel == snapshot.qualityLabel { return }
        snapshot.save(to: defaults)
        lastWritten = snapshot
        if jumped {
            onSnapshotUpdated?(snapshot, verifiedArtwork(for: snapshot), false)
            scheduleReload()
        }
    }

    private func verifiedArtwork(for snapshot: NowPlayingSnapshot) -> Bool {
        guard snapshot.artworkFileName != nil, let url = snapshot.artworkURL else { return false }
        return savedArtworkURL == url
    }

    func playback(didChangeLike status: LikeStatus, song: Song) {
        write()
    }

    func playbackDidStop() {
        clearSnapshot(reloadWidgets: true)
    }
}

private extension NowPlayingSnapshot {
    /// Whether two snapshots draw the same widget (position aside).
    func sameFace(as other: NowPlayingSnapshot) -> Bool {
        videoId == other.videoId && isPlaying == other.isPlaying && isLiked == other.isLiked
            && isExplicit == other.isExplicit && artworkFileName == other.artworkFileName
            && shuffleEnabled == other.shuffleEnabled && repeatMode == other.repeatMode
            && hasNext == other.hasNext && hasPrevious == other.hasPrevious
            && playbackStatus == other.playbackStatus && outputName == other.outputName
    }
}
