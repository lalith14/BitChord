import AVFoundation
import BitChordCore
import Canvas
import Downloads
import Foundation
import MediaPlayer
import Observation
import UIKit
import Playback

/// The lock-screen animated cover: the playing track's Canvas clip, resolved here and handed to
/// the engine for `MPMediaItemAnimatedArtwork`. Follows the player from `start()`
/// like ``CurrentTrackLyrics`` does, and deliberately not the player screen — the lock screen is
/// where the motion shows, whether or not Now Playing is open.
///
/// iOS-only on purpose: Android's engine publishes no animated artwork, so there is no port to
/// mirror. iOS 26+ takes it (`NowPlayingInfoBuilder` gates the publish); below that the still
/// cover stays as it always was and nothing here is even asked for.
///
/// Diagnostic only: one test on a device shows which link in the chain broke.
@MainActor
@Observable
final class LockArtDiagnostic {
    var decision = "idle"
}

@MainActor
final class CurrentTrackCanvas {
    let saved = CanvasDownloads()
    /// The last decision, for the nerd-stats overlay.
    let diagnostic = LockArtDiagnostic()
    /// Publishes to the engine: `app.player.engine.nowPlayingAnimatedArtworks`.
    private let publish: @MainActor ([NowPlayingAnimatedArtwork]) -> Void
    private let lookup: PlayerCanvasLookup
    private let cache: CanvasClipCache
    /// Whether a track with no animated cover gets its still cover full screen on the Lock Screen
    /// (the "Big cover in player" setting). (Lxxnnc's BitChord-iOS fork.)
    private var stillCover = true
    /// The cover a track with no clip is drawn from: the player's own download of it when the app
    /// wires that up, else fetched here.
    private let coverData: (@Sendable (URL) async -> Data?)?
    /// The still cover being made, one at a time, so a skip onto the next song joins the one already
    /// under way for it.
    private var making: (cover: URL, task: Task<URL?, Never>)?
    private var warming: Task<Void, Never>?
    /// What a cover, moving or still, is already out for: a second look for the same song (the
    /// network changing) doesn't put the still cover up over a clip.
    private var shown: Key?
    /// Downloads go through the app's HTTP session; tests stub it.
    private let session: URLSession
    /// Reads the clip's real pixel size off the asset (never from the URL), injectable so tests
    /// answer without decoding a video.
    private let videoSize: @Sendable (URL) async -> CGSize?
    /// Why the 3:4 tall clip is not wanted here, nil when it is (an iPhone whose system lists
    /// the 3x4 key): it is only fetched when it has somewhere to go. Injectable for tests.
    private let tallSkip: @MainActor () -> String?

    /// What the resolution belongs to: the track and the policy inputs. A change drops the clip
    /// at once, before the new lookup even starts.
    struct Key: Equatable {
        /// The engine's item, not only the song: a rendition swap (a quality upgrade) or the same
        /// song in another queue slot is a new item, and the engine drops the clip on every item
        /// change, so the resolver has to run again for it.
        var itemID: String?
        var videoId: String?
        /// Whether the album is known yet: it often lands a beat after the track opens, and a
        /// lookup run without it is only a provisional miss in CanvasRepository, retried once
        /// asked again with the album (as the player screen's canvas key does).
        var hasAlbum: Bool
        var allowed: Bool
        var spotifyFirst: Bool
        var spotifyDisabled: Bool = false
        var offline: CanvasArtwork?
    }

    /// The key for what one turn of policy and track state asks about, as the tracker reads it.
    static func key(itemID: String? = nil, song: Song?, allowed: Bool, spotifyFirst: Bool, spotifyDisabled: Bool = false,
                    offline: CanvasArtwork? = nil) -> Key {
        Key(itemID: itemID, videoId: song?.videoId, hasAlbum: song?.albumName?.isEmpty == false,
            allowed: allowed, spotifyFirst: spotifyFirst, spotifyDisabled: spotifyDisabled, offline: offline)
    }

    private var tracker: ChangeTracker?
    private var networkTask: Task<Void, Never>?
    private var wanted: Key?
    private var loader: Task<Void, Never>?


    init(
        lookup: PlayerCanvasLookup,
        cache: CanvasClipCache,
        session: URLSession = BitChordHTTP.session,
        videoSize: @escaping @Sendable (URL) async -> CGSize? = CurrentTrackCanvas.assetSize,
        tallSkip: @escaping @MainActor () -> String? = CurrentTrackCanvas.systemTallSkip,
        coverData: (@Sendable (URL) async -> Data?)? = nil,
        publish: @escaping @MainActor ([NowPlayingAnimatedArtwork]) -> Void
    ) {
        self.lookup = lookup
        self.cache = cache
        self.session = session
        self.videoSize = videoSize
        self.tallSkip = tallSkip
        self.coverData = coverData
        self.publish = publish
    }

    convenience init(app: AppModel) {
        self.init(
            lookup: app.canvas,
            cache: PlayerCanvasClips.cache,
            coverData: { await ArtworkImageCache.shared.data(for: $0) }
        ) { [weak app] in app?.player.engine.nowPlayingAnimatedArtworks = $0 }
    }

    /// Follows `player` from now on, resolving as the track or the policy changes — through the
    /// settings the canvas switch and Wi-Fi-only rule read, and the network, whose changes are
    /// tracked separately (``NetworkStatusProviding/statusUpdates()``) because the network is
    /// not itself observed.
    func follow(app: AppModel) {
        saved.follow(app)
        tracker?.cancel()
        tracker = ChangeTracker.track({ [weak app, weak self] in
            Self.key(itemID: app?.player.engine.currentItem?.id,
                     song: app?.player.currentSong,
                     allowed: Self.allowed(for: app),
                     spotifyFirst: app?.settings.prioritizeSpotifyCanvas ?? false,
                     spotifyDisabled: app?.settings.disableSpotifyCanvas ?? false,
                     offline: self?.saved.artwork(for: app?.player.currentSong))
        }) { [weak self, weak app] key in
            guard let self, let app else { return }
            // Re-keyed here, in the same turn as the change, not in the task below: a resolve
            // still in flight for the last track must stop counting as wanted before it can
            // land its clip on this one.
            self.rekey(key)
            Task { [weak self] in await self?.apply(from: app) }
        }
        // The network is not an observable AppModel member, so a metered flip re-applies here.
        // A flutter of statuses resolves a burst of tasks; each is idempotent, and the loader's
        // tag check keeps only the newest one's answer.
        networkTask?.cancel()
        let network = app.network
        networkTask = Task { [weak self, weak app] in
            for await _ in network.statusUpdates() {
                guard let app else { return }
                Task { [weak self] in await self?.apply(from: app) }
            }
        }
    }

    func stopFollowing() {
        saved.stop()
        tracker?.cancel()
        tracker = nil
        networkTask?.cancel()
        networkTask = nil
    }

    /// "Big cover in player" was switched: what is playing is worked out again.
    func stillCoverChanged(app: AppModel) {
        wanted = nil
        Task { [weak self] in await self?.apply(from: app) }
    }

    // MARK: - Resolving

    /// Re-resolves for what is playing now. Called when the tracked key changes or the network
    /// status does; idempotent across repeats of the same key.
    func apply(from app: AppModel) async {
        stillCover = app.settings.fullBleedArtwork
        let song = app.player.currentSong
        let allowed = Self.allowed(for: app)
        await update(itemID: app.player.engine.currentItem?.id, song: song, allowed: allowed,
                     spotifyFirst: app.settings.prioritizeSpotifyCanvas, spotifyDisabled: app.settings.disableSpotifyCanvas,
                     offline: saved.artwork(for: song))
    }

    /// Makes `key` the wanted one; on a change, drops the in-flight resolve and the last clip.
    private func rekey(_ key: Key) {
        guard key != wanted else { return }
        wanted = key
        loader?.cancel()
        loader = nil
        shown = nil
        // First act, before anything is looked up again: the last track's clip must not stand
        // in for this one's while the lookup runs.
        publish([])
    }

    /// What one turn of policy and track state resolves to. Test entry point.
    func update(itemID: String? = nil, song: Song?, allowed: Bool, spotifyFirst: Bool, spotifyDisabled: Bool = false,
                offline: CanvasArtwork? = nil) async {
        let key = Self.key(itemID: itemID, song: song, allowed: allowed,
                           spotifyFirst: spotifyFirst, spotifyDisabled: spotifyDisabled, offline: offline)
        rekey(key)
        guard let song else { diagnostic.decision = "no song"; return }
        // Nor below iOS 26, where the system takes no animated artwork at all: resolving here
        // would only spend downloads the dictionary has nowhere to put.
        guard #available(iOS 26.0, *) else { diagnostic.decision = "skipped: iOS below 26"; return }
        // A saved clip requires neither the catalogue nor a network connection. Without a clip to
        // look for, the still cover has nothing to wait for: on mobile data, with animated covers
        // off, offline and for a file on this phone it is all the Lock Screen gets.
        let skipped: String? = offline != nil ? nil
            : !allowed ? "skipped: canvas off or network unavailable"
            : song.localUri != nil ? "skipped: a local file" : nil
        diagnostic.decision = skipped ?? "looking up a clip"
        guard skipped == nil || stillCover else { return }
        loader?.cancel()
        let tag = key
        let loader = Task { [weak self] in
            guard let self else { return }
            if skipped != nil {
                await self.resolveStill(song, for: tag)
            } else {
                await self.resolve(song, spotifyFirst: spotifyFirst, for: tag)
            }
        }
        self.loader = loader
        await loader.value
    }

    private func resolve(_ song: Song, spotifyFirst: Bool, for tag: Key) async {
        var canvas = tag.offline
        if canvas == nil {
            // The still cover stands in while the catalogues are asked: at once when it is already
            // made, and started on when they take their time.
            let standIn: Task<Void, Never>? = !stillCover ? nil : Task { [weak self] in
                guard let self else { return }
                if !self.hasStill(song) {
                    guard (try? await Task.sleep(for: Self.standInDelay)) != nil else { return }
                }
                await self.resolveStill(song, for: tag)
            }
            canvas = await lookup.lookUpCanvas(for: song, spotifyFirst: spotifyFirst)
            standIn?.cancel()
        }
        guard stillWanted(tag) else { return }
        guard let canvas else {
            diagnostic.decision = "no clip for this track"
            if stillCover { await resolveStill(song, for: tag) }
            return
        }

        var main: NowPlayingAnimatedArtwork?
        var mainNote = "no 1x1 clip"
        var uncroppedPortraitCandidate = false

        let primarySquareSource: CanvasArtwork? = canvas.source == .spotify ? canvas.companionArtwork : canvas
        if let primarySquareSource {
            let (candidate, note) = await localClip(primarySquareSource, song: song, for: tag)
            guard stillWanted(tag) else { return }
            if let candidate, Self.isLockScreenSupportedAspect(candidate.pixels) {
                main = candidate
                mainNote = note
            } else if candidate != nil {
                uncroppedPortraitCandidate = true
                mainNote = "\(note) (9:16 cropped for 3x4)"
            } else {
                mainNote = note
            }
        }

        // The main clip goes out at once, not behind the tall one's download or crop.
        var published = main != nil
        if let main { show([main], for: tag) }
        // Ready before the player is next opened, so the sheet rises with the clip's own frame.
        await PlayerCanvasPosters.load(for: canvas)
        guard stillWanted(tag) else { return }
        if let companion = canvas.companionArtwork {
            await PlayerCanvasPosters.load(for: companion)
        }
        guard stillWanted(tag) else { return }

        // The 3:4 rendition beside it, for the iPhone's full-screen lock screen, under the same
        // switch and Wi-Fi rule the gate above already applied.
        var tallNote = "no tall clip"
        if let skip = tallSkip() {
            tallNote = skip
        } else if canvas.source == .spotify {
            let (tall, note) = await croppedTallClip(canvas, song: song, for: tag)
            guard stillWanted(tag) else { return }
            if let tall {
                tallNote = note
                show([main, tall].compactMap { $0 }, for: tag)
                published = true
            } else if let fallbackTallUrl = canvas.companionArtwork?.tallUrl {
                let (fallbackTall, fallbackNote) = await localClip(CanvasArtwork(url: fallbackTallUrl), song: song, for: tag)
                guard stillWanted(tag) else { return }
                tallNote = fallbackNote
                if let fallbackTall {
                    show([main, fallbackTall].compactMap { $0 }, for: tag)
                    published = true
                }
            } else {
                tallNote = note
            }
        } else if let tallUrl = canvas.tallUrl {
            let (tall, note) = await localClip(CanvasArtwork(url: tallUrl), song: song, for: tag)
            guard stillWanted(tag) else { return }
            tallNote = note
            if let tall {
                show([main, tall].compactMap { $0 }, for: tag)
                published = true
            }
        } else if uncroppedPortraitCandidate {
            let (tall, note) = await croppedTallClip(canvas, song: song, for: tag)
            guard stillWanted(tag) else { return }
            tallNote = note
            if let tall {
                show([main, tall].compactMap { $0 }, for: tag)
                published = true
            }
        } else if let companionSpotify = canvas.companionArtwork, companionSpotify.source == .spotify {
            let (tall, note) = await croppedTallClip(companionSpotify, song: song, for: tag)
            guard stillWanted(tag) else { return }
            tallNote = note
            if let tall {
                show([main, tall].compactMap { $0 }, for: tag)
                published = true
            }
        }
        diagnostic.decision = "clip \(mainNote) · 3x4: \(tallNote)"
            + (published ? " · handed to the engine" : ": skipped")
        // A clip that couldn't be fetched or has the wrong shape leaves the cover to stand.
        if !published, stillCover { await resolveStill(song, for: tag) }
    }

    private func croppedTallClip(
        _ canvas: CanvasArtwork, song: Song, for tag: Key
    ) async -> (NowPlayingAnimatedArtwork?, String) {
        let host = URL(string: canvas.url)?.host ?? "?"
        guard let croppedURL = await cache.fetchTallCroppedClip(for: canvas, session: session) else {
            return (nil, "from \(host) could not crop to 3:4")
        }
        guard let size = await videoSize(croppedURL), size.width > 0, size.height > 0 else {
            return (nil, "cropped \(host) has no readable video size")
        }
        let artwork = NowPlayingAnimatedArtwork(
            fileURL: croppedURL,
            pixels: size,
            artworkID: Self.artworkID(for: croppedURL, still: song.thumbnailUrl),
            itemID: tag.itemID
        )
        return (artwork, "\(Int(size.width))x\(Int(size.height)) (3:4 crop) from \(host)")
    }

    /// The still cover as a full-screen Lock Screen cover: ``StillCoverClip`` made from the cover and
    /// published as the 3:4 clip, slowly zooming. Made once per cover (kept in the clip cache).
    /// Where the tall key isn't offered (an iPad, an older system) nothing is made. (Lxxnnc's fork.)
    private func resolveStill(_ song: Song, for tag: Key) async {
        func note(_ text: String) {
            diagnostic.decision += " · still cover: \(text)"
            TrackLog.d("Canvas", "Lock Screen full cover for '\(song.title)': \(text)", about: song.videoId)
        }
        guard stillWanted(tag), shown != tag else { return }
        if let skip = tallSkip() { note(skip); return }
        guard let raw = song.artworkAt(ArtworkSize.player), let cover = URL(string: raw) else { note("no cover"); return }
        let ready = hasStill(song)
        let started = ContinuousClock.now
        let file = await stillFile(for: cover, priority: .userInitiated)
        guard stillWanted(tag) else { return }
        guard let file else { note("could not be made"); return }
        guard let size = await videoSize(file), size.width > 0, size.height > 0 else {
            note("has no readable video size")
            return
        }
        guard stillWanted(tag) else { return }
        let clip = NowPlayingAnimatedArtwork(
            fileURL: file,
            pixels: size,
            artworkID: "still/\(file.deletingPathExtension().lastPathComponent)",
            itemID: tag.itemID)
        show([clip], for: tag)
        note("\(Int(size.width))x\(Int(size.height)) slow-zoom clip handed to the Lock Screen, "
            + (ready ? "made ahead" : "made in \(TrackLog.ms(since: started)) ms"))
    }

    private func show(_ clips: [NowPlayingAnimatedArtwork], for tag: Key) {
        shown = tag
        publish(clips)
    }

    /// How long the catalogues get to answer before the still cover is started on.
    private static let standInDelay: Duration = .seconds(1)

    /// Whether `song`'s still cover is already made.
    private func hasStill(_ song: Song) -> Bool {
        guard let cover = song.artworkURL(at: ArtworkSize.player) else { return false }
        return cache.contains(StillCoverClip.cacheKey(for: cover))
    }

    /// The clip made from `cover`: from the cache, from the one being made, or made now (dropping
    /// one being made for another cover).
    private func stillFile(for cover: URL, priority: TaskPriority) async -> URL? {
        let key = StillCoverClip.cacheKey(for: cover)
        if let file = cache.localFile(for: key) { return file }
        if let making, making.cover == cover, !making.task.isCancelled { return await making.task.value }
        making?.task.cancel()
        let render = Self.renderStill(session: session, coverData: coverData)
        let task = Task(priority: priority) { [cache] () -> URL? in
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("still-cover-\(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: scratch) }
            guard await render(cover, scratch), !Task.isCancelled, let data = try? Data(contentsOf: scratch) else { return nil }
            return cache.store(data, for: key)
        }
        making = (cover, task)
        let file = await task.value
        if making?.task == task { making = nil }
        return file
    }

    /// Makes the next song's still cover while this one plays, so a skip finds it ready. Not in Low
    /// Power Mode, nor for a song already known to have a clip.
    func warmStill(for next: Song?) {
        warming?.cancel()
        guard stillCover, let next, tallSkip() == nil, !ProcessInfo.processInfo.isLowPowerModeEnabled,
              let cover = next.artworkURL(at: ArtworkSize.player) else { return }
        warming = Task(priority: .utility) { [weak self, lookup] in
            // Skipping through songs makes only the one it comes to rest before.
            guard (try? await Task.sleep(for: .seconds(4))) != nil else { return }
            guard await lookup.cachedCanvas(for: next, spotifyFirst: false) == nil else { return }
            // The song playing goes first.
            _ = await self?.making?.task.value
            guard !Task.isCancelled else { return }
            _ = await self?.stillFile(for: cover, priority: .utility)
        }
    }

    /// Fetches the cover and writes it as a clip: false on any failure, so the track keeps the
    /// plain square cover it had.
    nonisolated static func renderStill(
        session: URLSession, coverData: (@Sendable (URL) async -> Data?)? = nil
    ) -> @Sendable (URL, URL) async -> Bool {
        { cover, destination in
            do {
                let data: Data
                if let coverData {
                    guard let shared = await coverData(cover) else { return false }
                    data = shared
                } else {
                    let (fetched, response) = try await session.data(from: cover)
                    if let http = response as? HTTPURLResponse, http.statusCode / 100 != 2 { return false }
                    data = fetched
                }
                guard let image = StillCoverClip.decode(data) else { return false }
                try await StillCoverClip.write(image, to: destination)
                return true
            } catch {
                if !(error is CancellationError), !Task.isCancelled {
                    TrackLog.w("Canvas", "a moving cover made from the still one was given up on; the plain cover stays", error: error, about: nil)
                }
                return false
            }
        }
    }

    private static func isLockScreenSupportedAspect(_ pixels: CGSize) -> Bool {
        guard pixels.width > 0, pixels.height > 0 else { return false }
        let aspect = pixels.width / pixels.height
        return abs(aspect - 1) <= 0.1 || abs(aspect - 0.75) <= 0.075
    }

    /// One clip as a local file with its real pixel size, or nil and the step that failed.
    private func localClip(
        _ canvas: CanvasArtwork, song: Song, for tag: Key
    ) async -> (NowPlayingAnimatedArtwork?, String) {
        let host = URL(string: canvas.url)?.host ?? "?"
        // The local file under the system's rule: progressive MP4s download once to
        // CanvasClipCache and loop from disk; Apple's HLS is joined into one local MP4 there.
        guard let url = await cache.fetchLocalClip(for: canvas, session: session) else {
            return (nil, canvas.isHLS ? "HLS from \(host) could not be joined into a file" : "from \(host) did not download")
        }
        // A size that answers non-positively (corrupt video, audio-only) is as good as none:
        // no key can be chosen from it.
        guard let size = await videoSize(url), size.width > 0, size.height > 0 else {
            return (nil, "from \(host) has no readable video size")
        }
        let artwork = NowPlayingAnimatedArtwork(
            fileURL: url,
            pixels: size,
            artworkID: Self.artworkID(for: url, still: song.thumbnailUrl),
            itemID: tag.itemID
        )
        return (artwork, "\(Int(size.width))x\(Int(size.height)) from \(host)")
    }

    /// Still this key's turn, in the loader: a change of track, policy or network cancels and
    /// re-keys, and a stale resolution never lands.
    private func stillWanted(_ tag: Key) -> Bool {
        wanted == tag && !Task.isCancelled
    }

    /// The clip's identity together with its preview, per the system's rule that artworkID
    /// changes whenever either changes: the cache file name is itself a hash of the clip URL,
    /// which also names the preview (the clip's first frame); the cover URL stands for the still
    /// a square clip falls back to. "frame0" retires ids whose preview was the still cover, so
    /// the system drops the square previews it holds under them.
    static func artworkID(for clipFile: URL, still cover: String?) -> String {
        let clip = clipFile.deletingPathExtension().lastPathComponent
        return "\(clip)/frame0/\(cover ?? "none")"
    }

    /// The tall clip is for iPhone only (by design: iPad lists 1x1 alone, and Apple lays
    /// out the lock screen), and only where the system lists the 3x4 key. Nil when it is wanted,
    /// else why not, for the nerd-stats line.
    static func tallSkip(isPhone: Bool, offers3x4: Bool) -> String? {
        if !isPhone { return "iPad" }
        if !offers3x4 { return "not offered" }
        return nil
    }

    static func systemTallSkip() -> String? {
        guard #available(iOS 26.0, *) else { return "not offered" }
        return tallSkip(
            isPhone: UIDevice.current.userInterfaceIdiom == .phone,
            offers3x4: MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys.contains(MPNowPlayingInfoProperty3x4AnimatedArtwork))
    }

    private static func allowed(for app: AppModel?) -> Bool {
        guard let app else { return false }
        return app.network.status.isOnline && CanvasPolicy.isAllowed(
            animatedCanvas: app.settings.animatedCanvas,
            canvasOverCellular: app.settings.canvasOverCellular,
            network: app.network.status)
    }

    /// The real pixel size of the video at `url`, from the asset's own track — width, height and
    /// any rotation note it carries — never guessed from the URL. Nil when it reads as no video.
    @Sendable nonisolated static func assetSize(of url: URL) async -> CGSize? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform),
              size.width > 0, size.height > 0 else { return nil }
        let applied = CGRect(origin: .zero, size: size).applying(transform).size
        return CGSize(width: abs(applied.width), height: abs(applied.height))
    }
}

// MARK: - Offline Canvas

/// Serial, best-effort artwork downloads. Audio has already committed before a job is queued.
@MainActor
@Observable
final class CanvasDownloads {
    private struct Policy: Equatable {
        let enabled: Bool
        let allowed: Bool
        let spotifyFirst: Bool
        let spotifyDisabled: Bool

        @MainActor init(_ app: AppModel) {
            let settings = app.settings
            let network = app.network.status
            enabled = settings.downloadCanvas && settings.animatedCanvas
            allowed = enabled && network.isOnline && settings.downloadsAllowed(on: network)
                && settings.animatedCanvasAllowed(on: network)
            spotifyFirst = settings.prioritizeSpotifyCanvas
            spotifyDisabled = settings.disableSpotifyCanvas
        }
    }

    private struct Selection: Equatable {
        var id: String
        var artwork: CanvasArtwork?
        var playing: Bool
        var album: String?
    }

    private var current: Selection?
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var trackers: [ChangeTracker] = []
    @ObservationIgnored private var pending: [String: Song] = [:]
    @ObservationIgnored private var worker: Task<Void, Never>?

    func artwork(for song: Song?) -> CanvasArtwork? {
        guard let song, current?.id == song.videoId else { return nil }
        return current?.artwork
    }

    func follow(_ app: AppModel) {
        stop()
        self.app = app
        app.downloadLibrary.onDownloadSaved = { [weak self] song in self?.enqueue(song) }
        trackers.append(ChangeTracker.track({ [weak app] in app.map { Policy($0) } }) { [weak self] policy in
            guard let self, let policy else { return }
            self.worker?.cancel()
            self.worker = nil
            if !policy.enabled { self.pending.removeAll() }
            if let app = self.app, app.player.playWhenReady, let song = app.player.currentSong {
                self.enqueue(song)
            }
            self.startIfAllowed()
        })
        trackers.append(ChangeTracker.track({ [weak app] () -> Selection? in
            guard let app, let song = app.player.currentSong else { return nil }
            let artwork = Self.localArtwork(app, id: song.videoId)
            return Selection(id: song.videoId, artwork: artwork, playing: app.player.playWhenReady, album: song.albumName)
        }) { [weak self, weak app] selection in
            self?.current = selection
            if selection?.playing == true, selection?.artwork == nil, let song = app?.player.currentSong {
                self?.enqueue(song)
            }
        })
    }

    func stop() {
        trackers.forEach { $0.cancel() }
        trackers.removeAll()
        worker?.cancel()
        worker = nil
        pending.removeAll()
        app?.downloadLibrary.onDownloadSaved = nil
        current = nil
    }

    private static func localArtwork(_ app: AppModel, id: String) -> CanvasArtwork? {
        guard app.settings.animatedCanvas, let files = app.downloadLibrary.canvasFiles(for: id) else { return nil }
        let cover = files.cover.map { CanvasArtwork(url: $0.absoluteString, tallUrl: files.tall?.absoluteString) }
        let spotify = app.settings.disableSpotifyCanvas ? nil : files.spotify.map {
            CanvasArtwork(url: $0.absoluteString, source: .spotify)
        }
        guard var main = app.settings.prioritizeSpotifyCanvas ? spotify ?? cover : cover ?? spotify else { return nil }
        if let other = main.source == .spotify ? cover : spotify {
            main.companion = .init(url: other.url, tallUrl: other.tallUrl, source: other.source)
        }
        return main
    }

    private func enqueue(_ song: Song) {
        guard let app, Policy(app).enabled,
              let record = app.downloadLibrary.records[song.videoId], record.origin == .download,
              Self.localArtwork(app, id: song.videoId) == nil else { return }
        var request = song
        if request.albumName?.isEmpty != false { request.albumName = record.albumName }
        pending[record.path] = request
        startIfAllowed()
    }

    private func startIfAllowed() {
        guard worker == nil, !pending.isEmpty, let app, Policy(app).allowed else { return }
        worker = Task(priority: .utility) { [weak self, weak app] in
            guard let self, let app else { return }
            while !Task.isCancelled, let (path, song) = self.pending.first {
                let policy = Policy(app)
                guard policy.allowed else { break }
                if app.downloadLibrary.saved[song.videoId] == path {
                    await self.save(song, path: path, policy: policy, app: app)
                }
                guard !Task.isCancelled else { return }
                self.pending[path] = nil
            }
            if !Task.isCancelled { self.worker = nil }
        }
    }

    /// A missing or invalid rendition shouldn't discard the other clips for this song.
    private func fetch(_ candidate: CanvasArtwork?) async -> URL? {
        do {
            guard !Task.isCancelled, let candidate,
                  candidate.playbackURLs.allSatisfy({ $0.scheme == "https" }),
                  let file = await PlayerCanvasClips.cache.fetchLocalClip(for: candidate) else { return nil }
            guard await CurrentTrackCanvas.assetSize(of: file) != nil else {
                throw URLError(.cannotDecodeContentData)
            }
            return file
        } catch {
            if !Task.isCancelled { DebugLog.w("Canvas", "Skipping an unreadable video", error: error) }
            return nil
        }
    }

    private func save(_ song: Song, path: String, policy: Policy, app: AppModel) async {
        do {
            guard let artwork = await app.canvas.canvasFor(song, spotifyFirst: policy.spotifyFirst) else { return }
            let square = artwork.squareCoverArtwork
            let vertical = artwork.lyricsBackdropCanvas
            let cover = await fetch(square)
            let spotify = await fetch(vertical.source == .spotify && !policy.spotifyDisabled ? vertical : nil)
            let tall = await fetch(cover == nil ? nil : square?.tallUrl.map { CanvasArtwork(url: $0) })
            try Task.checkCancellation()
            guard Policy(app) == policy else { return }
            app.downloadLibrary.saveCanvas(for: song.videoId, audioPath: path, cover: cover, tall: tall, spotify: spotify)
        } catch is CancellationError {
            return
        } catch {
            DebugLog.w("Canvas", "Offline artwork unavailable", error: error)
        }
    }
}
