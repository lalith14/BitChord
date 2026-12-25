// Persistent offline FIFO queue and retry flusher for failed Last.fm and ListenBrainz scrobbles.
import BitChordCore
import Foundation

public enum ScrobbleSubmissionOutcome: Sendable, Hashable {
    case sent
    case retryLater
    case rejectedPermanent
}

public struct PendingScrobble: Codable, Hashable, Sendable, Identifiable {
    public enum Service: String, Codable, Hashable, Sendable {
        case lastFM
        case listenBrainz
    }

    public var id: UUID
    public var service: Service
    public var artist: String
    public var title: String
    public var album: String?
    public var durationSeconds: Int?
    public var timestamp: Int64
    public var startMs: Int64
    public var endMs: Int64
    public var primaryArtistOnly: Bool
    public var queuedAt: Date

    public init(
        id: UUID = UUID(),
        service: Service,
        artist: String,
        title: String,
        album: String? = nil,
        durationSeconds: Int? = nil,
        timestamp: Int64,
        startMs: Int64 = 0,
        endMs: Int64 = 0,
        primaryArtistOnly: Bool = false,
        queuedAt: Date = Date()
    ) {
        self.id = id
        self.service = service
        self.artist = artist
        self.title = title
        self.album = album
        self.durationSeconds = durationSeconds
        self.timestamp = timestamp
        self.startMs = startMs
        self.endMs = endMs
        self.primaryArtistOnly = primaryArtistOnly
        self.queuedAt = queuedAt
    }

    /// Reconstructs a `Song` payload for ListenBrainz retries from stored non-secret metadata.
    var listenBrainzSong: Song {
        let durationText = durationSeconds.map { seconds in
            String(format: "%d:%02d", max(seconds, 0) / 60, max(seconds, 0) % 60)
        }
        return Song(
            videoId: "queued:\(id.uuidString)",
            title: title,
            artist: artist,
            durationText: durationText,
            albumName: album
        )
    }
}

/// Stores offline/failed scrobble submissions to disk and replays them once connectivity returns.
public actor ScrobbleQueue {
    public static let maxEntries = 500

    public static var defaultFileURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "BitChord", directoryHint: .isDirectory)
            .appending(path: "pending_scrobbles.json", directoryHint: .notDirectory)
    }

    private let fileURL: URL
    private let maxEntries: Int
    private var entries: [PendingScrobble] = []
    private var loaded = false
    private var isFlushing = false

    public init(fileURL: URL = ScrobbleQueue.defaultFileURL, maxEntries: Int = ScrobbleQueue.maxEntries) {
        self.fileURL = fileURL
        self.maxEntries = max(1, maxEntries)
    }

    public func pendingCount() async -> Int {
        await loadIfNeeded()
        return entries.count
    }

    public func enqueue(_ item: PendingScrobble) async {
        await loadIfNeeded()
        guard !item.title.isEmpty else { return }
        if entries.contains(where: {
            $0.service == item.service
                && $0.timestamp == item.timestamp
                && $0.title == item.title
                && $0.artist == item.artist
        }) {
            return
        }
        entries.append(item)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        await save()
        TrackLog.d("Scrobbling", "queued offline \(item.service.rawValue) scrobble (\(entries.count) pending)")
    }

    /// Replays queued scrobbles FIFO; stops per-provider when a transient failure is hit.
    @discardableResult
    public func flush(
        lastFM: LastFMClient? = nil,
        canSendLastFM: Bool = false,
        listenBrainz: ListenBrainzClient? = nil,
        listenBrainzToken: String? = nil,
        canSendListenBrainz: Bool = false
    ) async -> Int {
        await loadIfNeeded()
        guard !isFlushing, !entries.isEmpty else { return 0 }
        isFlushing = true
        defer { isFlushing = false }

        // Sent or refused for good. Anything queued while a send is awaited stays: the actor takes other
        // calls then, so what is left can't be worked out from the list this started with.
        var settled = Set<UUID>()
        var sentCount = 0
        var lastFMBlocked = !canSendLastFM || lastFM == nil
        let token = listenBrainzToken ?? ""
        var listenBrainzBlocked = !canSendListenBrainz || listenBrainz == nil || token.isEmpty

        for item in entries {
            switch item.service {
            case .lastFM:
                guard !lastFMBlocked, let lastFM else {
                    continue
                }
                let outcome = await lastFM.scrobbleOutcome(
                    artist: item.artist,
                    track: item.title,
                    timestamp: item.timestamp,
                    album: item.album,
                    durationSeconds: item.durationSeconds
                )
                switch outcome {
                case .sent:
                    sentCount += 1
                    settled.insert(item.id)
                case .retryLater:
                    lastFMBlocked = true
                case .rejectedPermanent:
                    settled.insert(item.id)
                    TrackLog.w("Scrobbling", "dropped rejected queued Last.fm scrobble '\(item.title)'")
                }

            case .listenBrainz:
                guard !listenBrainzBlocked, let listenBrainz else {
                    continue
                }
                let durationMsOverride = item.durationSeconds.map { Int64($0) * 1_000 }
                let outcome = await listenBrainz.submitFinishedOutcome(
                    token: token,
                    song: item.listenBrainzSong,
                    startMs: item.startMs,
                    endMs: item.endMs,
                    durationMsOverride: durationMsOverride,
                    primaryArtistOnly: item.primaryArtistOnly
                )
                switch outcome {
                case .sent:
                    sentCount += 1
                    settled.insert(item.id)
                case .retryLater:
                    listenBrainzBlocked = true
                case .rejectedPermanent:
                    settled.insert(item.id)
                    TrackLog.w("Scrobbling", "dropped rejected queued ListenBrainz scrobble '\(item.title)'")
                }
            }
        }

        if !settled.isEmpty {
            entries.removeAll { settled.contains($0.id) }
            await save()
            if sentCount > 0 {
                TrackLog.d("Scrobbling", "flushed \(sentCount) queued scrobble(s); \(entries.count) remaining")
            }
        }
        return sentCount
    }

    private func loadIfNeeded() async {
        guard !loaded else { return }
        loaded = true
        do {
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
            let data = try Data(contentsOf: fileURL)
            entries = try JSONDecoder().decode([PendingScrobble].self, from: data)
        } catch {
            TrackLog.w("Scrobbling", "failed reading pending scrobbles", error: error)
            entries = []
        }
    }

    private func save() async {
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(entries)
            try data.write(to: fileURL, options: [.atomic])
            var url = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        } catch {
            TrackLog.w("Scrobbling", "failed saving pending scrobbles", error: error)
        }
    }
}
