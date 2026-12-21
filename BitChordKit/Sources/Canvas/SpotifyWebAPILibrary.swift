// Reads Spotify Web API library pages using the app's authorized, read-only account session.
import BitChordCore
import Foundation

public protocol SpotifyLibraryReading: Sendable {
    func playlists() async throws -> [SpotifyPlaylist]
    func cover(playlistId: String) async -> String?
    func tracks(playlistId: String, onPage: @Sendable ([SpotifyTrack]) async -> Void) async throws -> [SpotifyTrack]
}

extension SpotifyLibraryClient: SpotifyLibraryReading {}

public struct SpotifyWebAPILibrary: SpotifyLibraryReading {
    public typealias Load = @Sendable (_ path: String, _ offset: Int?) async throws -> Data
    private let load: Load

    public init(load: @escaping Load) {
        self.load = load
    }

    private struct Page<Item: Decodable>: Decodable {
        let items: [Item?]
        let next: String?
        let total: Int?
    }

    private struct Image: Decodable { let url: String }
    private struct Owner: Decodable { let display_name: String? }
    private struct Count: Decodable { let total: Int? }
    private struct Playlist: Decodable {
        let id: String?
        let name: String?
        let images: [Image]?
        let owner: Owner?
        let items: Count?
        let tracks: Count?
    }

    private struct Artist: Decodable { let name: String? }
    private struct Album: Decodable {
        let name: String?
        let images: [Image]?
    }
    private struct Track: Decodable {
        let id: String?
        let type: String?
        let name: String?
        let artists: [Artist]?
        let album: Album?
        let duration_ms: Int?
        let explicit: Bool?
    }
    private struct Entry: Decodable {
        let is_local: Bool?
        let item: Track?
        let track: Track?

        var song: SpotifyTrack? {
            guard is_local != true, let song = item ?? track, song.type == "track",
                  let id = song.id, let title = song.name else { return nil }
            return SpotifyTrack(
                id: id, title: title, artist: song.artists?.compactMap(\.name).joined(separator: ", ") ?? "",
                album: song.album?.name, durationSec: song.duration_ms.map { $0 / 1000 },
                thumbnailUrl: song.album?.images?.first?.url, isExplicit: song.explicit ?? false
            )
        }
    }

    private func pages<Item: Decodable, Value: Sendable>(
        _ path: String, transform: (Item) -> Value?, onPage: @Sendable ([Value]) async -> Void
    ) async throws -> [Value] {
        var result: [Value] = []
        var offset = 0
        do {
            while true {
                try Task.checkCancellation()
                let data = try await load(path, offset)
                let page = try JSONDecoder().decode(Page<Item>.self, from: data)
                let values = page.items.compactMap { $0.flatMap(transform) }
                try Task.checkCancellation()
                if !values.isEmpty {
                    result.append(contentsOf: values)
                    await onPage(values)
                }
                guard page.next != nil, !page.items.isEmpty else { return result }
                // Null, local and non-music entries also occupy positions on the server.
                offset += page.items.count
                if let total = page.total, offset >= total { return result }
            }
        } catch {
            if !(error is CancellationError) { DebugLog.w("SpotifyLibrary", "Could not load a Spotify library page") }
            throw error
        }
    }

    public func playlists() async throws -> [SpotifyPlaylist] {
        do {
            return try await pages("me/playlists", transform: { (playlist: Playlist) -> SpotifyPlaylist? in
                guard let id = playlist.id, let name = playlist.name else { return nil }
                return SpotifyPlaylist(
                    id: id, name: name, owner: playlist.owner?.display_name ?? "",
                    coverUrl: playlist.images?.first?.url, trackCount: playlist.items?.total ?? playlist.tracks?.total ?? 0
                )
            }, onPage: { _ in })
        } catch {
            if !(error is CancellationError) { DebugLog.d("SpotifyLibrary", "Playlists unavailable") }
            throw error
        }
    }

    private func playlistPath(_ id: String) throws -> String {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw SpotifyLibraryError.invalidResponse
        }
        return "playlists/" + id
    }

    public func cover(playlistId: String) async -> String? {
        if playlistId == SpotifyBrowse.likedId { return SpotifyBrowse.likedCoverUrl }
        do {
            let data = try await load(playlistPath(playlistId), nil)
            return try JSONDecoder().decode(Playlist.self, from: data).images?.first?.url
        } catch {
            if !(error is CancellationError) { DebugLog.d("SpotifyLibrary", "Playlist cover unavailable") }
            return nil
        }
    }

    public func tracks(
        playlistId: String, onPage: @Sendable ([SpotifyTrack]) async -> Void
    ) async throws -> [SpotifyTrack] {
        do {
            let path = playlistId == SpotifyBrowse.likedId ? "me/tracks" : try playlistPath(playlistId) + "/items"
            return try await pages(path, transform: { (entry: Entry) in entry.song }, onPage: onPage)
        } catch {
            if !(error is CancellationError) { DebugLog.d("SpotifyLibrary", "Tracks unavailable") }
            throw error
        }
    }
}
