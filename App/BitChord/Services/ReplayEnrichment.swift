import BitChordCore
import Foundation
import Integrations
import OSLog
import Replay

// Ports what Android's ListeningRecorder (`enriched`) and ArtistFacts' worker do around the
// Replay: finds out what the queue didn't carry about a track, and fills in each artist's
// picture, page and genres.
//
// Most tracks reach the player with no album (a home card, a search hit, an AutoPlay suggestion),
// so the album chart would be empty for nearly everyone, and artist rows would have no page to
// open. The lookups run from the recorder's own ticks, so listening with the phone in a pocket
// is credited too, and never hold a sample back.

@MainActor
final class ReplayEnrichment {
    /// The gap between artist lookups (Android's `REQUEST_SPACING_MS`), so a backfill after an
    /// update doesn't hammer YouTube Music or the genre provider.
    nonisolated static let requestSpacing: Duration = .milliseconds(1_500)
    private static let youTubeIdLength = 11

    private let stats: ReplayListeningStats
    private let facts: ReplayArtistFacts
    private let trackLinks: @Sendable (String) async throws -> Song
    private var extras: [String: Song] = [:]
    private var asked: Set<String> = []
    /// When a failed lookup may be tried again; a sample arrives every few seconds, so without a
    /// gap an offline device would make a request per tick.
    private var retryAt: [String: ContinuousClock.Instant] = [:]
    private let retryGap: Duration
    private var draining = false

    /// - `searchArtist`: the top hit of a YouTube Music artist search for the name.
    /// - `topTags`: Tags in vote order. A nil result means a temporary failure.
    init(
        stats: ReplayListeningStats,
        facts: ReplayArtistFacts,
        spacing: Duration = ReplayEnrichment.requestSpacing,
        retryGap: Duration = .seconds(60),
        trackLinks: @escaping @Sendable (String) async throws -> Song,
        searchArtist: @escaping @Sendable (String) async -> ReplayArtistCard?,
        topTags: @escaping @Sendable (String) async -> [String]?
    ) {
        self.stats = stats
        self.facts = facts
        self.trackLinks = trackLinks
        self.retryGap = retryGap
        facts.cardProvider = { name in
            try? await Task.sleep(for: spacing)
            return await searchArtist(name)
        }
        facts.tagProvider = { [weak facts] name in
            do {
                try await Task.sleep(for: spacing)
                guard facts?.genresEnabled == true else { return nil }
                return await topTags(name)
            } catch {
                Logger().debug("Replay genre lookup cancelled")
                return nil
            }
        }
    }

    /// `song` with whatever the lookup has found so far.
    ///
    /// Returns the song unchanged while the request is in flight rather than holding the sample
    /// back: a few seconds filed without an album is a few seconds missing from the album chart,
    /// and waiting on the network would be a few seconds missing from everything.
    func enriched(_ song: Song) -> Song {
        if let extra = extras[song.videoId] {
            var filled = song
            filled.isPodcast = song.isPodcast || extra.isPodcast
            filled.artistId = song.artistId ?? extra.artistId
            filled.albumId = song.albumId ?? extra.albumId
            filled.albumName = song.albumName ?? extra.albumName
            filled.thumbnailUrl = song.thumbnailUrl ?? extra.thumbnailUrl
            return filled
        }
        if song.albumName != nil && song.artistId != nil { return song }
        // Only tracks YouTube can answer for: a file on the device and an add-on's track carry
        // ids this endpoint has never heard of, and asking would be a failed request per play.
        if song.localUri != nil || song.videoId.count != Self.youTubeIdLength { return song }
        if let at = retryAt[song.videoId], ContinuousClock.now < at { return song }
        if asked.insert(song.videoId).inserted {
            let videoId = song.videoId
            Task {
                guard let found = try? await self.trackLinks(videoId) else {
                    // A failure is not an answer: forgotten, so a later sample asks again.
                    self.asked.remove(videoId)
                    self.retryAt[videoId] = .now + self.retryGap
                    return
                }
                self.extras[videoId] = found
                // Credits what was already banked for the track before the answer landed.
                // Off the main thread: it reads every month on record from disk the first time.
                await Task.detached(priority: .utility) { [stats] in stats.noteMetadata(found) }.value
            }
        }
        return song
    }

    /// Looks up the artists the recorder has noticed, one at a time, when there are any waiting.
    func drainArtistsIfNeeded() {
        guard !draining, !facts.pendingArtists.isEmpty else { return }
        draining = true
        Task {
            await self.facts.resolvePending()
            self.draining = false
        }
    }
}

/// Use personal Last.fm credentials first when configured.
enum LastFMArtistTags {
    static func url(artist: String, apiKey: String) -> URL? {
        var components = URLComponents(string: LastFMConfiguration.defaultEndpoint)
        components?.queryItems = [
            URLQueryItem(name: "method", value: "artist.gettoptags"),
            URLQueryItem(name: "artist", value: artist),
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "autocorrect", value: "1"),
            URLQueryItem(name: "format", value: "json"),
        ]
        return components?.url
    }

    /// The tag names in an answer, highest first; none for anything unreadable.
    static func names(in data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tags = (json["toptags"] as? [String: Any])?["tag"] as? [[String: Any]]
        else { return [] }
        return tags.compactMap { $0["name"] as? String }
    }

    static func fetch(artist: String, apiKey: String, session: URLSession) async -> [String] {
        guard !apiKey.isEmpty, let url = LastFMArtistTags.url(artist: artist, apiKey: apiKey),
              let (data, response) = try? await session.musicSession().data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return [] }
        return names(in: data)
    }
}

/// Match the artist, a credited alias or the sort name before accepting community tags.
private struct MusicBrainzSearch: Decodable {
    struct Alias: Decodable { let name: String }
    struct Tag: Decodable { let name: String; let count: Int? }
    struct Artist: Decodable {
        let name: String
        let sortName: String?
        let aliases: [Alias]?
        let tags: [Tag]?
        enum CodingKeys: String, CodingKey {
            case name, aliases, tags
            case sortName = "sort-name"
        }
    }
    let artists: [Artist]

    func tags(for name: String) -> [String] {
        func matches(_ candidate: String) -> Bool {
            candidate.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame
        }
        let hit = artists.first { artist in
            matches(artist.name) || artist.sortName.map(matches) == true ||
                artist.aliases?.contains { matches($0.name) } == true
        }
        return (hit?.tags ?? []).sorted { ($0.count ?? 0) > ($1.count ?? 0) }.map(\.name)
    }
}

enum MusicBrainzArtistTags {
    static func fetch(artist: String, session: URLSession) async -> [String]? {
        guard let host = Bundle.main.object(forInfoDictionaryKey: "MUSICBRAINZ_HOST") as? String,
              let contact = Bundle.main.object(forInfoDictionaryKey: "MUSICBRAINZ_CONTACT") as? String,
              !host.isEmpty, !contact.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/ws/2/artist/"
        let escaped = artist.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        components.queryItems = [
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "5"),
            URLQueryItem(name: "query", value: "artist:\"\(escaped)\"")
        ]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("\(BitChordHTTP.UserAgent.versioned()) (\(contact))", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.musicSession().data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                Logger().debug("Replay genre lookup unavailable")
                return nil
            }
            return try JSONDecoder().decode(MusicBrainzSearch.self, from: data).tags(for: artist)
        } catch {
            Logger().debug("Replay genre lookup failed: \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }
}
