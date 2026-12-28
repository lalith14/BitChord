import BitChordCore
import Foundation

/// What each add-on last said is left of its daily limit, for the Music sources page. Only ever the
/// add-on's own figure, read off answers to questions asked anyway: nothing is asked to learn it.
/// Kept across launches, or every opening of the app would claim the day hadn't started.
public final class AddonCredits: @unchecked Sendable {
    public static let shared = AddonCredits(defaults: .standard)
    /// Posted when a figure changes, from whichever thread heard it.
    public static let didChange = Notification.Name("sources.addonCredits.didChange")

    /// A row's line.
    public enum Line: Hashable, Sendable {
        /// `resets`: when the limit starts afresh.
        case left(Int, of: Int, resets: Date)
        case usedUp(back: Date)
        /// It counts credits, and hasn't been asked anything since they started afresh.
        case notUsedYet
    }

    private struct Figure {
        var left: Double
        var limit: Double
        var at: Date
    }

    private let defaults: UserDefaults?
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var figures: [String: Figure]

    init(defaults: UserDefaults?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        let stored = defaults?.dictionary(forKey: Self.key) as? [String: [Double]] ?? [:]
        figures = stored.compactMapValues { values in
            guard values.count == 3 else { return nil }
            return Figure(left: values[0], limit: values[1], at: Date(timeIntervalSince1970: values[2]))
        }
    }

    /// Files what `source` (a config id) said in its `X-RateLimit-…` headers.
    func note(left: String, limit: String?, for source: String?) {
        guard let source, let left = Double(left), let limit = limit.flatMap(Double.init),
              left.isFinite, limit.isFinite, limit > 0, limit < 1_000_000 else { return }
        let figure = Figure(left: min(max(left, 0), limit), limit: limit, at: now())
        lock.withLock {
            figures[source] = figure
            defaults?.set(figures.mapValues { [$0.left, $0.limit, $0.at.timeIntervalSince1970] }, forKey: Self.key)
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// The line for `config`, or nil for one that never said it counts credits. Muzo Data does, so an
    /// account of its that was never asked has a line too.
    public func line(for config: SourceConfig) -> Line? {
        guard config.kind == .addon else { return nil }
        let figure = lock.withLock { figures[config.id] }
        guard figure != nil || MuzoRefetch.isMuzo(config) else { return nil }
        let at = now()
        guard let figure, figure.at <= at.addingTimeInterval(60), Self.reset(after: figure.at) > at else { return .notUsedYet }
        let resets = Self.reset(after: figure.at)
        let whole = Int(figure.left.rounded(.down))
        return whole > 0 ? .left(whole, of: Int(figure.limit.rounded()), resets: resets) : .usedUp(back: resets)
    }

    /// Forgets a removed source.
    func forget(_ source: String) {
        lock.withLock {
            guard figures.removeValue(forKey: source) != nil else { return }
            defaults?.set(figures.mapValues { [$0.left, $0.limit, $0.at.timeIntervalSince1970] }, forKey: Self.key)
        }
    }

    /// Muzo Data's day turns at midnight UTC (11 am in a Melbourne summer).
    static func reset(after date: Date) -> Date {
        let day: TimeInterval = 86_400
        return Date(timeIntervalSince1970: (date.timeIntervalSince1970 / day).rounded(.down) * day + day)
    }

    private static let key = "sources.addonCredits.v1"
}
