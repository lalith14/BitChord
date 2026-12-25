import BitChordCore
import CryptoKit
import Foundation

/// The lyrics last found for each track, kept on disk so a track still has them with no
/// connection (the offline backup plays without one), and a song played often isn't looked up
/// everywhere each time. Written whenever a lookup succeeds. Read before one while the copy is
/// recent (``recent(_:asked:wantsWordSync:)``), and whatever its age when one comes back empty.
public final class LyricsDiskStore: Sendable {
    /// How many tracks are kept; the oldest go first.
    static let limit = 3_000

    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// `Application Support/BitChord/Lyrics`, kept out of device backups: everything in it can be
    /// fetched again.
    public static var standard: LyricsDiskStore {
        LyricsDiskStore(directory: URL.applicationSupportDirectory.appending(path: "BitChord", directoryHint: .isDirectory)
            .appending(path: "Lyrics", directoryHint: .isDirectory))
    }

    /// Bumped when the saved shape changes; a file of another version is treated as not saved.
    private static let version = 1

    private struct Saved: Codable {
        var version: Int
        var source: String
        var lines: [LyricLine]
        /// When it was found, and which sources were asked, in what order. Absent in older files.
        var savedAt: Date?
        var asked: String?
    }

    /// How long a copy stands in for a lookup: one nothing could improve on, and one with lines
    /// timed but not words, for a listener who would rather have those.
    static let goodFor: TimeInterval = 14 * 86_400
    static let improvableFor: TimeInterval = 3 * 86_400

    /// A digest of the id: no two ids share a file, and no id can name a path outside the directory.
    private func file(for videoId: String) -> URL? {
        guard !videoId.isEmpty else { return nil }
        let name = SHA256.hash(data: Data(videoId.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: name + ".json")
    }

    public func save(_ result: LyricsResult, for videoId: String, asked: String? = nil, at date: Date = Date()) {
        // Community syncs stay in the current playback session only.
        guard result.source != .spicyLyrics, let file = file(for: videoId),
              let data = try? JSONEncoder().encode(Saved(version: Self.version, source: result.source.rawValue, lines: result.lines,
                                                       savedAt: date, asked: asked)) else { return }
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var folder = directory
            try? folder.setResourceValues(values)
        }
        try? data.write(to: file, options: .atomic)
        // ponytail: pruned on a random one in fifty saves, off the caller's thread; an index if
        // the listing ever shows up in a profile.
        if Int.random(in: 0..<50) == 0 { Task.detached(priority: .utility) { self.prune() } }
    }

    /// The saved copy when it is new enough to use without asking anyone: found by asking these same
    /// sources (`asked`), and timed. Plain text is always worth another look.
    public func recent(_ videoId: String, asked: String, wantsWordSync: Bool, now: Date = Date()) -> LyricsResult? {
        guard let saved = read(videoId), saved.asked == asked, let savedAt = saved.savedAt, let result = load(videoId),
              result.isTimed || result.isWordSynced else { return nil }
        let life = result.isWordSynced || !wantsWordSync ? Self.goodFor : Self.improvableFor
        return (0..<life).contains(now.timeIntervalSince(savedAt)) ? result : nil
    }

    private func read(_ videoId: String) -> Saved? {
        guard let file = file(for: videoId), let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.version == Self.version else { return nil }
        return saved
    }

    public func load(_ videoId: String) -> LyricsResult? {
        guard let file = file(for: videoId), let saved = read(videoId),
              let source = LyricsSource(rawValue: saved.source), !saved.lines.isEmpty else { return nil }
        if source == .spicyLyrics {
            // Pre-migration responses lack attribution and a trustworthy fetch date.
            do { try FileManager.default.removeItem(at: file) }
            catch { DebugLog.w("Lyrics", "Could not discard a legacy community sync", error: error) }
            return nil
        }
        return LyricsResult(source: source, lines: saved.lines)
    }

    func prune() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        guard files.count > Self.limit else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (file, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - Self.limit) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
