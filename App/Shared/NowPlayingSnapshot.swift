import Foundation

/// What the home-screen widget shows: the current track and the player's state, written by the app
/// into the App Group whenever either changes (Android's widget RemoteViews update).
///
/// Compiled into both the app and the widget. The app writes with ``save(to:)``; the widget reads
/// with ``load(from:)`` in its timeline provider. The artwork is copied into the group container
/// (``artworkFileName``) because a widget renders from local data and should not wait on the
/// network for a cover.
struct NowPlayingSnapshot: Codable, Hashable {
    /// Bumped when the shape changes incompatibly; a reader ignores a snapshot it doesn't know.
    static let currentVersion = 1

    var version: Int = NowPlayingSnapshot.currentVersion
    var videoId: String
    var title: String
    var artist: String
    var albumName: String?
    /// The remote cover, sized for the widget.
    var artworkURL: String?
    /// A JPEG of the cover in the App Group container (relative to its root), when one was saved.
    var artworkFileName: String?
    var isPlaying: Bool
    var isLiked: Bool
    var shuffleEnabled: Bool
    /// "OFF" / "ALL" / "ONE".
    var repeatMode: String
    var hasNext: Bool
    var hasPrevious: Bool
    var positionMs: Int64
    var durationMs: Int64
    /// When ``positionMs`` was sampled, so a widget can extrapolate a progress bar while playing.
    var updatedAt: Date
    /// Active audio route display name (for example "Phone speaker" or connected AirPods).
    var outputName: String? = nil
    /// Serialized pipeline state ("idle", "resolving", "buffering", "playing", "paused", "ended", "failed").
    var playbackStatus: String? = nil
    /// Optional human-readable error/unavailable message when `playbackStatus == "failed"`.
    var statusMessage: String? = nil
    /// Whether the active track carries an explicit advisory label.
    var isExplicit: Bool? = nil
    /// The measured quality worth a tag ("Hi-Res Lossless", "Lossless", "Dolby Atmos"), nil otherwise.
    var qualityLabel: String? = nil

    /// Where snapshots live: the App Group's defaults.
    static let defaultsKey = "now_playing_snapshot"
    static let artworkFileName = "now_playing_artwork.jpg"

    /// Where the song is at `now`, in seconds, counting on from ``positionMs`` while it plays.
    func elapsed(at now: Date) -> TimeInterval {
        max(0, Double(positionMs) / 1_000 + max(0, now.timeIntervalSince(updatedAt)))
    }

    /// What a widget should show at `now`. A song that would have ended a while ago and still says it
    /// plays was left by an app that iOS closed, which had no chance to say otherwise: it is shown
    /// paused at its end. The app writes the next song, or the same one over again, as it starts, so
    /// `slack` only has to cover that change.
    func settled(at now: Date, slack: TimeInterval = 15) -> NowPlayingSnapshot {
        guard isPlaying, durationMs > 0, elapsed(at: now) > Double(durationMs) / 1_000 + slack else { return self }
        var paused = self
        paused.isPlaying = false
        paused.positionMs = durationMs
        paused.playbackStatus = "paused"
        return paused
    }

    static var sharedDefaults: UserDefaults? { UserDefaults(suiteName: SharedConstants.appGroup) }

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedConstants.appGroup)
    }

    /// The snapshot last written, or nil (nothing played yet, or an unknown version).
    static func load(from defaults: UserDefaults? = sharedDefaults) -> NowPlayingSnapshot? {
        guard let data = defaults?.data(forKey: defaultsKey),
              let snapshot = try? JSONDecoder().decode(NowPlayingSnapshot.self, from: data),
              snapshot.version == currentVersion else { return nil }
        return snapshot
    }

    func save(to defaults: UserDefaults? = NowPlayingSnapshot.sharedDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults?.set(data, forKey: Self.defaultsKey)
    }

    /// Nothing is playing any more (the queue was cleared).
    static func clear(from defaults: UserDefaults? = sharedDefaults) {
        defaults?.removeObject(forKey: defaultsKey)
    }

    /// Removes the cached widget cover image from the App Group container.
    static func clearArtwork() {
        guard let root = containerURL else { return }
        try? FileManager.default.removeItem(at: root.appending(path: artworkFileName))
    }

    /// The saved cover, when there is one.
    var artworkFileURL: URL? {
        guard let artworkFileName, let root = Self.containerURL else { return nil }
        return root.appending(path: artworkFileName)
    }
}
