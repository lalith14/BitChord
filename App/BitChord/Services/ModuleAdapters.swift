import BitChordCore
import Foundation
import InnerTube
import Lyrics
import Playback
import PlaybackQueue
import Sources
import StreamResolution

// The small protocols each module declares for what it needs from another (README "Module
// boundaries"), implemented here where both sides are visible.

/// StreamResolution's view of the signed-in session, read from InnerTube on every resolve so a
/// profile switch applies to the next stream (InnerTube report, "Wiring the app has to write").
struct InnerTubeStreamAuth: StreamAuthProvider {
    let client: InnerTubeClient

    func streamAuthSession() async -> StreamAuthSession? {
        let identity = await client.requestIdentity()
        guard let cookie = identity.cookie else { return nil }
        return StreamAuthSession(
            cookie: cookie,
            authUser: identity.authUser,
            pageId: identity.pageId,
            dataSyncId: identity.onBehalfOfUser,
            // Only a visitor id minted for this session: an anonymous one would sign requests as
            // somebody else.
            visitorData: identity.visitorDataIsSessionBound ? identity.visitorData : nil,
            webRemixClientVersion: identity.liveClientVersion
        )
    }
}

/// YouTube's own streams as Core's ``StreamResolving``: what Sources injects as its YouTube leg
/// and what the refresh of an expired YouTube URL goes back to. Never the SourceResolver itself,
/// which would recurse (Sources report).
struct YouTubeStreamResolving: StreamResolving {
    let resolver: StreamResolver
    let network: any NetworkStatusProviding

    /// Only a confirmed restriction should stop the engine's automatic retry loop.
    private struct RestrictedAudio: PermanentPlaybackError, AudioSourceUnavailable {
        let verdict: String
        var errorDescription: String? { verdict }
    }

    func resolveStream(for song: Song, request: StreamRequest) async throws -> ResolvedStream {
        switch request.purpose {
        case .download:
            do {
                let stream = try await resolver.resolveForDownload(
                    song.videoId, maxKbps: request.maxKbps ?? Int.max, codec: request.youtubeDownloadCodec ?? .aac
                )
                return Self.resolved(stream)
            } catch StreamResolutionError.permanentlyUnplayable(let reason) {
                TrackLog.w("Downloads", reason, about: song.videoId)
                throw RestrictedAudio(verdict: reason)
            } catch StreamResolutionError.downloadUnavailable(let message) {
                TrackLog.w("Downloads", message, about: song.videoId)
                throw AudioSourcesExhausted(L10n.tr("track_audio_unavailable"))
            } catch StreamResolutionError.connectionFailed {
                throw AudioConnectionLost(L10n.noInternetConnection)
            }
        case .playback:
            // The playback ceiling is read by the resolver itself through its configuration
            // (`playbackCeilingKbps`), which follows the same per-network setting.
            do {
                return Self.resolved(try await resolver.resolve(song.videoId))
            } catch StreamResolutionError.permanentlyUnplayable(let reason) {
                throw RestrictedAudio(verdict: reason)
            } catch StreamResolutionError.connectionFailed {
                // Told apart from YouTube having nothing, which gives up at once (K007-K/BitChord
                // f157eee5 tells them apart; the player waiting and trying again is this fork's).
                throw AudioConnectionLost(L10n.noInternetConnection)
            } catch StreamResolutionError.noPlayableStream(let detail) {
                TrackLog.w("Player", detail, about: song.videoId)
                // An HTTP rejection alone says nothing about the phone's connectivity.
                throw AudioSourcesExhausted(network.status.isOnline ? L10n.tr("track_audio_unavailable") : L10n.noInternetConnection)
            }
        }
    }

    static func resolved(_ stream: ResolvedYouTubeStream) -> ResolvedStream {
        ResolvedStream(
            url: stream.url,
            origin: .youtube,
            mimeType: stream.mimeType,
            format: StreamFormat(codec: codec(of: stream.mimeType), kbps: stream.kbps),
            headers: stream.mediaHeaders,
            loudnessDb: stream.loudnessDb,
            contentLength: stream.contentLength,
            expiresAt: stream.expiresAt,
            durationSeconds: stream.approxDurationMs.map { Int($0 / 1_000) }
        )
    }

    /// `audio/mp4; codecs="mp4a.40.2"` → "aac"; `audio/webm; codecs="opus"` → "opus".
    static func codec(of mimeType: String) -> String? {
        let lower = mimeType.lowercased()
        if lower.contains("mp4a") { return "aac" }
        if lower.contains("opus") { return "opus" }
        if lower.contains("mp4") { return "aac" }
        return nil
    }
}

/// InnerTube's songs search, for Sources' YouTube source and for matching device files to a
/// YouTube seed.
struct InnerTubeSongSearch: YouTubeSongSearching {
    let repository: YTMusicRepository

    func searchSongs(_ query: String) async throws -> [Song] {
        try await repository.search(query: query, filter: .songs).compactMap(\.song)
    }
}

/// AutoPlay and "Start radio" from YouTube Music's `RDAMVM` watch queue.
struct InnerTubeRadioSource: AutoplayRadioSource {
    let repository: YTMusicRepository
    /// Pure YouTube (Settings), readable off the main thread.
    var pure: @Sendable () -> Bool = { false }

    var keepsYouTubeOrder: Bool { pure() }

    /// A source-backed row (`src:<config>::<track>`) has no YouTube id, so it is matched on YouTube
    /// first, as Android's `youtubeSeedFor` did; a file on this device has no station at all.
    func youtubeSeed(for song: Song) async -> String? {
        if song.localUri != nil || song.videoId.hasPrefix("file:") || song.videoId.hasPrefix("ipod-library:")
            || song.videoId.hasPrefix(LocalBrowseID.playlistPrefix) || song.videoId.hasPrefix("local:") {
            return nil
        }
        guard SourceRegistry.parseTrackKey(song.videoId) != nil else { return song.videoId }
        // The station is YouTube's radio for this match, so a wrong match is a wrong station.
        return await Self.youtubeMatch(for: song, repository: repository, purpose: "AutoPlay seed", closeOnly: false)
    }

    /// The YouTube song an add-on song (`src:<config>::<track>`) stands for, found by searching
    /// YouTube Music for its title and artist; nil for anything else or when nothing turns up.
    /// Logs the match, so a wrong one can be seen.
    ///
    /// - Parameter closeOnly: only a song that really is this one. A like or a play sent under
    ///   YouTube's top search result taught the account about somebody else's song; a radio only
    ///   needs somewhere to start.
    static func youtubeMatch(for song: Song, repository: YTMusicRepository, purpose: String, closeOnly: Bool) async -> String? {
        guard SourceRegistry.parseTrackKey(song.videoId) != nil else { return nil }
        // The history, a like and AutoPlay each searched for the same song.
        if let known = closeMatches.value[song.videoId] {
            TrackLog.d("Recommendations", "\(purpose): using the YouTube match already found (\(known))", about: song.videoId)
            return known
        }
        let query = "\(song.title) \(song.primaryArtist)"
        let candidates = (try? await repository.search(query: query, filter: .songs).compactMap(\.song)) ?? []
        let target = TrackMatcher.targetOf(song)
        let best = TrackMatcher.best(candidates, target)
        if let best { closeMatches.value[song.videoId] = best.videoId }
        let picked = best ?? (closeOnly ? nil : candidates.first)
        if let picked {
            TrackLog.i("Recommendations", "\(purpose): add-on song '\(song.title)' by \(song.primaryArtist) "
                + "matched to YouTube's '\(picked.title)' by \(picked.primaryArtist) (\(picked.videoId))"
                + (best == nil ? ": no close match, YouTube's top search result used" : ""), about: song.videoId)
        } else {
            TrackLog.w("Recommendations", "\(purpose): no \(closeOnly ? "close " : "")YouTube match for add-on song '\(song.title)' by "
                + "\(song.primaryArtist)", about: song.videoId)
        }
        return picked?.videoId
    }

    /// Add-on songs whose close YouTube match is known, until the app is closed.
    private static let closeMatches = LockedValue<[String: String]>([:])

    func radio(seedVideoId: String) async throws -> [Song] {
        try await repository.radio(videoId: seedVideoId)
    }

    /// Played from a YouTube playlist, the station follows the playlist (its automix, as YouTube
    /// Music's app continues one); otherwise, or if that comes back empty, the song's own radio.
    func radio(seedVideoId: String, for seedSong: Song) async throws -> [Song] {
        if let browseId = seedSong.playbackSourceId, browseId.hasPrefix("VL"), browseId.count > 4 {
            let playlistId = String(browseId.dropFirst(2))
            do {
                let mix = try await repository.automix(playlistId: playlistId, videoId: seedVideoId)
                if !mix.isEmpty {
                    TrackLog.i("Recommendations", "AutoPlay asked YouTube for the automix of playlist \(playlistId) "
                        + "after \(seedVideoId)", about: seedSong.videoId)
                    return mix
                }
                TrackLog.i("Recommendations", "playlist \(playlistId)'s automix came back empty; using the song's radio",
                           about: seedSong.videoId)
            } catch {
                TrackLog.w("Recommendations", "playlist \(playlistId)'s automix failed (\(error.localizedDescription)); "
                    + "using the song's radio", about: seedSong.videoId)
            }
        }
        TrackLog.i("Recommendations", "AutoPlay asked YouTube for the song radio of \(seedVideoId)", about: seedSong.videoId)
        return try await repository.radio(videoId: seedVideoId)
    }
}

/// The two YouTube lyric sources reach InnerTube through the signed-in client, so lyrics that need
/// the account (and the account's region) come back the same as on YouTube Music.
struct InnerTubeLyricsClient: LyricsInnerTubeClient {
    let client: InnerTubeClient

    func next(videoId: String) async throws -> Data {
        try await client.next(videoId: videoId).serialized()
    }

    func browse(browseId: String, params: String?) async throws -> Data {
        try await client.browse(browseId, params: params).serialized()
    }

    func browseMobile(browseId: String, params: String?) async throws -> Data {
        try await client.browseMobile(browseId, params: params).serialized()
    }

    func transcript(videoId: String) async throws -> Data {
        try await client.transcript(videoId: videoId).serialized()
    }
}
