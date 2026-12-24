import Foundation

/// How fast audio has really been arriving, measured off the transfers the audio cache makes.
///
/// iOS says neither how strong the signal is nor how much the connection carries; the transfers
/// do. Every finished response of at least ``minimumBytes`` is a sample, timed from its first byte
/// to its last (the connection's setup and the server's wait before answering left out) and marked
/// cellular or not by the system's own metrics. The estimate is the fastest of the recent samples
/// on that kind of connection: what the link has carried, so one slow server doesn't drag it down,
/// while a link gone slow shows as soon as every recent sample is.
///
/// YouTube's own hosts are left out: they can pace a download to the music's rate on purpose. That
/// says nothing about the link, and read as one it could hold the lossless sources off a fast
/// connection for good, with nothing else fetched to say otherwise.
public final class ConnectionSpeed: @unchecked Sendable {
    /// The one the app's transfers report to.
    public static let shared = ConnectionSpeed()

    public struct Sample: Hashable, Sendable {
        public var kbps: Double
        public var cellular: Bool
        public var at: Date
        /// The server it came from; nil when that isn't known.
        public var host: String?
    }

    /// Smaller responses are mostly the connection's ramp-up, not its speed.
    public static let minimumBytes: Int64 = 256 * 1_024
    /// Shorter transfers are timed too coarsely to count.
    public static let minimumSeconds: TimeInterval = 0.05
    /// How long a sample speaks for the connection.
    public static let window: TimeInterval = 90
    /// Samples on the connection before there is an estimate: one transfer is too easily a fluke.
    public static let minimumSamples = 2
    /// The most samples held.
    static let kept = 16
    /// How long a stall counts as a sign of a slow connection.
    public static let stallWindow: TimeInterval = 5 * 60

    private let lock = NSLock()
    private var samples: [Sample] = []
    private var stalledAt: Date?
    private var observers: [UUID: @Sendable () -> Void] = [:]

    public init() {}

    /// Records the responses of a finished transfer.
    public func record(_ metrics: URLSessionTaskMetrics) {
        for transaction in metrics.transactionMetrics {
            guard let start = transaction.responseStartDate, let end = transaction.responseEndDate,
                  !Self.isPacedHost(transaction.request.url?.host) else { continue }
            record(bytes: transaction.countOfResponseBodyBytesReceived, seconds: end.timeIntervalSince(start),
                   cellular: transaction.isCellular, at: end, host: transaction.request.url?.host?.lowercased())
        }
    }

    /// Records `bytes` that took `seconds` to arrive, if the transfer was large enough to say anything.
    public func record(bytes: Int64, seconds: TimeInterval, cellular: Bool, at: Date = Date(), host: String? = nil) {
        guard bytes >= Self.minimumBytes, seconds >= Self.minimumSeconds else { return }
        let sample = Sample(kbps: Double(bytes) * 8 / seconds / 1_000, cellular: cellular, at: at, host: host)
        let notify: [@Sendable () -> Void] = lock.withLock {
            samples.append(sample)
            if samples.count > Self.kept { samples.removeFirst(samples.count - Self.kept) }
            return Array(observers.values)
        }
        notify.forEach { $0() }
    }

    /// The connection's speed in kbps, cellular or not, from the samples of the last ``window``
    /// seconds; nil with fewer than ``minimumSamples`` of them.
    public func estimateKbps(cellular: Bool, now: Date = Date()) -> Double? {
        let recent = lock.withLock {
            samples.filter { $0.cellular == cellular && now.timeIntervalSince($0.at) <= Self.window }
        }
        guard recent.count >= Self.minimumSamples else { return nil }
        return recent.map(\.kbps).max()
    }

    /// Notes that a song ran out of audio mid-play: with it, a slow reading is believed.
    public func noteStall(at: Date = Date()) {
        let notify: [@Sendable () -> Void] = lock.withLock {
            stalledAt = at
            return Array(observers.values)
        }
        notify.forEach { $0() }
    }

    /// Whether a slow reading says something about the connection and not just about one server: a
    /// song has stalled lately, or more than one server was slow. A single add-on server that sends
    /// at 2 Mbit/s looked like a slow connection, and held lossless off for minutes on fast Wi-Fi.
    public func slownessIsConfirmed(cellular: Bool, now: Date = Date()) -> Bool {
        lock.withLock {
            if let stalledAt, now.timeIntervalSince(stalledAt) <= Self.stallWindow { return true }
            let recent = samples.filter { $0.cellular == cellular && now.timeIntervalSince($0.at) <= Self.window }
            return recent.contains { $0.host == nil } || Set(recent.compactMap(\.host)).count > 1
        }
    }

    /// Calls `onSample` after every sample recorded, on the recording thread, until
    /// ``stopObserving(_:)`` with the token returned.
    public func observe(_ onSample: @escaping @Sendable () -> Void) -> UUID {
        let token = UUID()
        lock.withLock { observers[token] = onSample }
        return token
    }

    public func stopObserving(_ token: UUID) {
        _ = lock.withLock { observers.removeValue(forKey: token) }
    }

    /// Forgets every sample.
    public func reset() {
        lock.withLock {
            samples.removeAll()
            stalledAt = nil
        }
    }

    /// YouTube's media hosts, which pace what they send.
    static func isPacedHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "googlevideo.com" || host.hasSuffix(".googlevideo.com")
    }
}
