import Foundation

/// How many songs and searches each add-on was asked for today, for the log: an add-on with a daily
/// limit counts them, and the log is where a day's use can be held against its own figure.
///
/// A day runs from 00:00 UTC, when Muzo Data's limit starts over. Kept in `UserDefaults`, so a
/// relaunch goes on counting; holds a source's config id and two numbers, never an address.
final class AddonUsage: @unchecked Sendable {
    static let shared = AddonUsage(defaults: .standard)

    struct Count: Equatable {
        var songs = 0
        var searches = 0
    }

    private let defaults: UserDefaults?
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var day = 0
    private var counts: [String: Count] = [:]

    init(defaults: UserDefaults?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        guard let stored = defaults?.dictionary(forKey: Self.key) else { return }
        day = stored["day"] as? Int ?? 0
        for (source, value) in stored["counts"] as? [String: [Int]] ?? [:] where value.count == 2 {
            counts[source] = Count(songs: value[0], searches: value[1])
        }
    }

    /// Notes a request about to be sent to `endpoint` (`/stream/<id>`, `/search`); others don't count.
    func note(_ endpoint: String, source: String) {
        let isSong = endpoint.hasPrefix("/stream"), isSearch = endpoint.hasPrefix("/search")
        guard isSong || isSearch else { return }
        let count: Count = lock.withLock {
            let today = Self.day(of: now())
            if today != day {
                day = today
                counts = [:]
            }
            var count = counts[source] ?? Count()
            if isSong { count.songs += 1 } else { count.searches += 1 }
            counts[source] = count
            defaults?.set(["day": day, "counts": counts.mapValues { [$0.songs, $0.searches] }] as [String: Any], forKey: Self.key)
            return count
        }
        let start = Date(timeIntervalSince1970: TimeInterval(Self.day(of: now())) * 86_400)
        SourcesLog.d("addon \(source.prefix(8)) asked for \(count.songs) songs and \(count.searches) searches since \(AddonClient.clock(start))")
    }

    func count(of source: String) -> Count {
        lock.withLock { day == Self.day(of: now()) ? counts[source] ?? Count() : Count() }
    }

    private static func day(of date: Date) -> Int { Int(date.timeIntervalSince1970 / 86_400) }
    private static let key = "sources.addonUsage.v1"
}
