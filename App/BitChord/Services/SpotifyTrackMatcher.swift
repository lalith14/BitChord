// Resolves Spotify playlist tracks into playable YouTube Music tracks with bounded concurrency.

import BitChordCore
import Canvas
import Foundation
import InnerTube
import os
import Sources

private let spotifyMatcherLog = Logger(subsystem: "com.music.bitchord", category: "SpotifyMatcher")

/// Identity markers and placeholder helpers for Spotify tracks before YouTube matching finishes.
enum SpotifySongMarker {
    static let pendingPrefix = "sp_pending:"
    static let missingPrefix = "sp_missing:"

    static func isPending(_ song: Song) -> Bool {
        song.videoId.hasPrefix(pendingPrefix)
    }

    static func isMissing(_ song: Song) -> Bool {
        song.videoId.hasPrefix(missingPrefix)
    }

    static func isUnplayable(_ song: Song) -> Bool {
        isPending(song) || isMissing(song)
    }

    static func placeholder(for track: SpotifyTrack, index: Int) -> Song {
        Song(
            videoId: "\(pendingPrefix)\(index):\(track.id)",
            title: track.title,
            artist: track.artist,
            thumbnailUrl: track.thumbnailUrl,
            durationText: track.durationSec.map(formatDuration),
            albumName: track.album,
            isExplicit: track.isExplicit ? true : nil
        )
    }

    static func markMissing(_ placeholder: Song) -> Song {
        guard isPending(placeholder) else { return placeholder }
        var copy = placeholder
        copy.videoId = missingPrefix + placeholder.videoId.dropFirst(pendingPrefix.count)
        return copy
    }

    static func playableSongs(in songs: [Song]) -> [Song] {
        songs.filter { !isUnplayable($0) }
    }

    private static func formatDuration(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

/// What an import found on YouTube Music.
struct SpotifyMatchedTracks: Sendable {
    /// In the playlist's order, ``unsure`` ones included.
    var songs: [Song] = []
    /// Tracks nothing matched properly, saved as the first search result instead: worth a look.
    var unsure: [(track: SpotifyImportTrack, saved: Song)] = []
    var unmatched: [SpotifyImportTrack] = []
}

/// Searches YouTube Music and selects the best catalogue match for a Spotify track.
enum SpotifyTrackMatcher {
    private static let knownLanguages = [
        "Tamil", "Telugu", "Kannada", "Malayalam", "Hindi",
        "English", "Punjabi", "Marathi", "Bengali", "Bhojpuri", "Gujarati",
    ]

    static func match(_ track: SpotifyTrack, using repository: YTMusicRepository) async -> Song? {
        let target = TrackMatcher.Target(
            track.title,
            track.artist,
            durationSec: track.durationSec,
            album: track.album,
            isExplicit: track.isExplicit ? true : nil
        )
        return await resolve(title: track.title, artist: track.artist, target: target, language: nil, using: repository)?.song
    }

    static func resolveImportedTracks(
        _ tracks: [SpotifyImportTrack],
        language: String?,
        using repository: YTMusicRepository,
        onProgress: @MainActor @Sendable (Int, Int) -> Void
    ) async -> SpotifyMatchedTracks {
        let total = tracks.count
        guard total > 0 else { return SpotifyMatchedTracks() }

        let cleanedLang = normalizedLanguage(language)
        let concurrencyLimit = 4
        var matchedPairs: [(Int, SpotifyImportTrack, Match?)] = []
        matchedPairs.reserveCapacity(total)
        var completed = 0

        await withTaskGroup(of: (Int, SpotifyImportTrack, Match?).self) { group in
            var iterator = tracks.enumerated().makeIterator()
            for _ in 0..<concurrencyLimit {
                guard let (idx, track) = iterator.next() else { break }
                group.addTask {
                    let target = TrackMatcher.Target(track.title, track.artist)
                    return (idx, track, await resolve(title: track.title, artist: track.artist, target: target, language: cleanedLang, using: repository))
                }
            }

            while let result = await group.next() {
                matchedPairs.append(result)
                completed += 1
                await onProgress(completed, total)

                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if let (idx, track) = iterator.next() {
                    group.addTask {
                        let target = TrackMatcher.Target(track.title, track.artist)
                        return (idx, track, await resolve(title: track.title, artist: track.artist, target: target, language: cleanedLang, using: repository))
                    }
                }
            }
        }

        var found = SpotifyMatchedTracks()
        for (_, track, match) in matchedPairs.sorted(by: { $0.0 < $1.0 }) {
            guard let match else {
                found.unmatched.append(track)
                continue
            }
            found.songs.append(match.song)
            if !match.isSure { found.unsure.append((track, match.song)) }
        }
        return found
    }

    private static func normalizedLanguage(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.caseInsensitiveCompare("No Preference") != .orderedSame,
              trimmed.caseInsensitiveCompare("Multilingual") != .orderedSame else {
            return nil
        }
        return trimmed
    }

    private struct Match: Sendable {
        let song: Song
        /// Whether ``TrackMatcher`` accepted it, rather than its being the first result.
        let isSure: Bool

        init?(_ candidates: [Song], _ target: TrackMatcher.Target) {
            if let best = TrackMatcher.best(candidates, target) {
                song = best
                isSure = true
            } else if let first = candidates.first {
                song = first
                isSure = false
            } else {
                return nil
            }
        }
    }

    private static func resolve(
        title: String,
        artist: String,
        target: TrackMatcher.Target,
        language: String?,
        using repository: YTMusicRepository
    ) async -> Match? {
        var components = [title, artist].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if let language { components.append(language) }
        let query = components.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        do {
            let results = try await repository.search(query: query, filter: .songs)
            let candidates: [Song] = results.compactMap { result in
                switch result {
                case .topTrack(let song), .track(let song):
                    return song
                case .browse:
                    return nil
                }
            }
            let bestMatch = Match(candidates, target)
            guard let language, !candidates.isEmpty else {
                return bestMatch
            }
            let conflicting = knownLanguages
                .filter { $0.caseInsensitiveCompare(language) != .orderedSame }
                .map { $0.lowercased() }
            let filtered = candidates.filter { candidate in
                let meta = "\(candidate.title) \(candidate.artist) \(candidate.albumName ?? "")".lowercased()
                return !conflicting.contains { lang in
                    meta.contains("(\(lang))") || meta.contains("\(lang) version") || meta.contains("\(lang) song")
                }
            }
            return Match(filtered, target) ?? bestMatch
        } catch is CancellationError {
            return nil
        } catch {
            spotifyMatcherLog.debug("Spotify track match failed for '\(title, privacy: .public)': \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
