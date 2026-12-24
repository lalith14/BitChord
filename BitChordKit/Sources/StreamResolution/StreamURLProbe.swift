import BitChordCore
import Foundation

/// Reads from a URL before trusting it. Port of `StreamResolver.probe`.
///
/// This is the whole difference between a track that fails and a track that fails *visibly and
/// instantly*. A URL that 403s is indistinguishable from a good one until something reads from
/// it; handed to AVPlayer, the failure surfaces as a track that spins and never starts.
///
/// The range has to be as large as the real fetch will ask for, not a token one: a URL minted
/// for a session Google has reservations about serves small ranges to anybody and then refuses
/// the multi-megabyte ranges listening is made of. It starts past the first megabyte when the
/// file is that long, because some clients' URLs serve the opening and 403 everything after —
/// measured today for ANDROID_VR, whose URLs stop at about a minute of audio. Sixteen kilobytes
/// of the answer still have to actually arrive, so a response that stalls after its headers is
/// a failure too. The headers are the ones the media fetch will really use.
struct StreamURLProbe: Sendable {
    /// Which kind of internet address a googlevideo URL was made for. Only the kind: the `ip` it
    /// names is the listener's own address and never leaves this function.
    static func addressType(madeFor url: URL) -> String { addressType(of: url.streamQueryValue("ip")) }

    static func addressType(of address: String?) -> String {
        guard let address, !address.isEmpty else { return "an unknown address type" }
        return address.contains(":") ? "IPv6" : "IPv4"
    }

    enum Verdict: Equatable, Sendable {
        /// Served media bytes; safe to play and to cache.
        case ok
        /// Answered, but refused this request — the client is the problem.
        case refused
        /// Never got an answer worth interpreting; blame nothing in particular.
        case unreachable
    }

    /// Preserve the distinction between denied access, stale URLs and transport errors.
    struct Check: Equatable, Sendable {
        let verdict: Verdict
        var statusCode: Int?
        static let unreachable = Check(verdict: .unreachable)
    }

    let session: URLSession
    /// Short, because waiting out a long timeout is indistinguishable from the stall being tested for.
    var timeout: TimeInterval = 6

    /// Where googlevideo stops authorising some clients' URLs (InnerTubeX: "CDN 403 after 1 MiB").
    static let authBoundaryBytes: Int64 = 1024 * 1024
    /// How much of the answer must actually arrive, to catch a stalled body.
    static let readBytes: Int64 = 16 * 1024
    static let refusalCodes: Set<Int> = [403, 404, 410]

    /// The byte range the probe asks for: past the auth boundary when the file is long enough,
    /// and as wide as one real range request for this client.
    static func probeRange(for url: URL) -> ClosedRange<Int64> {
        let length = url.streamQueryValue("clen").flatMap { Int64($0) }
        let start: Int64 = (length.map { $0 > authBoundaryBytes + readBytes } ?? false) ? authBoundaryBytes : 0
        let chunk = StreamPlayerClient.rangeBytes(for: url)
        let (sum, overflow) = start.addingReportingOverflow(chunk)
        let limit = overflow ? Int64.max : sum
        let end = min(limit, length ?? Int64.max) - 1
        return start...max(start, end)
    }

    func probe(_ url: URL, headers: [String: String], videoId: String? = nil) async -> Verdict {
        await check(url, headers: headers, videoId: videoId).verdict
    }

    func check(_ url: URL, headers: [String: String], videoId: String?) async -> Check {
        let range = Self.probeRange(for: url)
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = timeout
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        let session = self.session
        let timeout = self.timeout

        return await withTaskGroup(of: Check?.self) { group in
            group.addTask { await Self.read(request, session: session, videoId: videoId) }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                } catch {
                    // The media request finished before the deadline.
                    return nil
                }
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            guard let verdict = first else {
                streamLog.warning("probe timed out after \(timeout, privacy: .public)s")
                return .unreachable
            }
            return verdict
        }
    }

    private static func read(_ request: URLRequest, session: URLSession, videoId: String?) async -> Check {
        do {
            let (bytes, response) = try await session.musicSession().bytes(for: request, delegate: ProbeRouteLog(videoId: videoId))
            // Stop the multi-megabyte transfer once the sample has answered the check.
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { return .unreachable }
            let code = http.statusCode
            let type = http.mimeType?.lowercased() ?? "unknown"
            guard (200...299).contains(code), type.hasPrefix("audio/") else {
                // Keep signed URLs and headers out of the shareable track log.
                let itag = request.url?.streamQueryValue("itag").flatMap(Int.init) ?? 0
                TrackLog.w("Streams", "Audio check itag \(itag): HTTP \(code), \(type)", about: videoId)
                if refusalCodes.contains(code) || code == 416 || (200...299).contains(code) {
                    return Check(verdict: .refused, statusCode: code)
                }
                return .unreachable
            }
            // Headers can arrive long before a body that never does. Insisting on the bytes is
            // the point: a trickle that yields its first byte and stalls is a failure too.
            var received: Int64 = 0
            for try await _ in bytes {
                received += 1
                if received >= readBytes { return Check(verdict: .ok, statusCode: code) }
            }
            return .unreachable
        } catch {
            if !(error is CancellationError) {
                streamLog.warning("probe failed: \(error.localizedDescription, privacy: .public)")
            }
            return .unreachable
        }
    }
}

/// Logs how each checked link was opened: the answer, the connection, and whether the address type
/// it was made for is the one it was opened over. googlevideo can refuse a link when the two differ,
/// and other apps report it refusing IPv6 in particular; this is what shows whether that happens
/// here. Never logs an address.
private final class ProbeRouteLog: NSObject, URLSessionTaskDelegate, Sendable {
    private let videoId: String?

    init(videoId: String?) { self.videoId = videoId }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let last = metrics.transactionMetrics.last, let url = last.request.url,
              let status = (last.response as? HTTPURLResponse)?.statusCode else { return }
        let route = last.isProxyConnection ? "a proxy" : StreamURLProbe.addressType(of: last.remoteAddress)
        TrackLog.d("Streams", "Link check: HTTP \(status), made for \(StreamURLProbe.addressType(madeFor: url)), opened over "
            + "\(route) on \(last.isCellular ? "mobile data" : "Wi-Fi")", about: videoId)
    }
}
