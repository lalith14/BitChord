// ActivityKit attributes and lightweight now-playing content state shared across app and widget extension.

#if canImport(ActivityKit)
import ActivityKit
import Foundation

@available(iOS 17.0, *)
struct PlaybackLiveActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var videoId: String
        var title: String
        var artist: String
        var albumName: String?
        /// App Group relative filename for the currently verified cover image, nil while waiting on download.
        var artworkFileName: String?
        /// Incremented when the App Group cover file is replaced so ActivityKit refreshes the rendered image.
        var artworkRevision: Int
        var isPlaying: Bool
        var isLiked: Bool
        var hasNext: Bool
        var hasPrevious: Bool
        var positionMs: Int64
        var durationMs: Int64
        var updatedAt: Date
        var outputName: String?
        var playbackStatus: String?
        var statusMessage: String?
        var isExplicit: Bool? = nil
        /// The measured quality worth a tag ("Hi-Res Lossless", "Lossless", "Dolby Atmos"), nil otherwise.
        var qualityLabel: String? = nil
        /// A small JPEG of the cover (at most 72 pixels a side), carried in the update itself for when
        /// the shared App Group folder can't be used (a signer that strips the App Group): the Live
        /// Activity reads ``artworkFileName`` from that folder, and with no folder it had no picture.
        /// Sized by the app to keep the whole update under ActivityKit's 4 KB limit.
        var thumbnail: Data? = nil

        /// Projects into ``NowPlayingSnapshot`` so Live Activity views reuse ``WidgetFace`` and ``WidgetArt``.
        func asSnapshot(artworkURL: String? = nil) -> NowPlayingSnapshot {
            NowPlayingSnapshot(
                videoId: videoId,
                title: title,
                artist: artist,
                albumName: albumName,
                artworkURL: artworkURL,
                artworkFileName: artworkFileName,
                isPlaying: isPlaying,
                isLiked: isLiked,
                shuffleEnabled: false,
                repeatMode: "OFF",
                hasNext: hasNext,
                hasPrevious: hasPrevious,
                positionMs: positionMs,
                durationMs: durationMs,
                updatedAt: updatedAt,
                outputName: outputName,
                playbackStatus: playbackStatus,
                statusMessage: statusMessage,
                isExplicit: isExplicit,
                qualityLabel: qualityLabel
            )
        }
    }

    /// Fixed identifier for BitChord's single now-playing Live Activity session.
    var sessionTag: String = "now_playing"
}
#endif
