import BitChordCore
import CryptoKit
import Foundation

/// Until when each add-on asked to be left alone (its last 429), kept across launches: a daily limit
/// lasts hours, and an app that forgot it on closing asked again at every opening, each time holding
/// the first song up for a few seconds to be told the same.
///
/// Shared by every client of one add-on, so its Test button, which works on a client of its own, can
/// lift the rest for the one that plays songs. Holds a source's config id, a fingerprint of its
/// address and a time, never the address.
final class AddonRest: @unchecked Sendable {
    static let shared = AddonRest(defaults: .standard)

    private let defaults: UserDefaults?
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var rests: [String: Date]
    /// Rests read from the last launch and not yet mentioned in the log.
    private var carried: Set<String>

    init(defaults: UserDefaults?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        let stored = defaults?.dictionary(forKey: Self.key) as? [String: Date] ?? [:]
        // Nothing asks for more than a day; a longer one is a clock that was wrong.
        let latest = now().addingTimeInterval(AddonClient.restAfterRateLimitCap)
        rests = stored.filter { $0.value > now() && $0.value <= latest }
        carried = Set(rests.keys)
    }

    func until(_ addon: String) -> Date? {
        lock.withLock { rests[addon] }.flatMap { $0 > now() ? $0 : nil }
    }

    func rest(_ addon: String, until: Date?) {
        lock.withLock {
            carried.remove(addon)
            rests[addon] = until
            rests = rests.filter { $0.value > now() }
            defaults?.set(rests, forKey: Self.key)
        }
    }

    /// The rest `addon` was still under when the app was opened, the first time this is asked.
    func takeCarriedOver(_ addon: String) -> Date? {
        guard lock.withLock({ carried.remove(addon) }) != nil else { return nil }
        return until(addon)
    }

    static func name(source: String?, base: String) -> String { "\(source ?? "-"):\(AddonLinks.fingerprint(base).prefix(12))" }
    private static let key = "sources.addonRest.v1"
}

/// The links add-ons gave for songs, kept on the phone so a song played again the same day isn't
/// asked for again: every ask counts towards an add-on's daily limit. The caller tries a link before
/// using it. Filed under a fingerprint of the request, whose address carries the add-on's key.
final class AddonLinks: @unchecked Sendable {
    static let shared = AddonLinks(file: URL.cachesDirectory.appending(path: "addon-links-v1.json"))

    struct Link: Codable {
        var stream: AddonStream
        var at: Date
        var lossless: Bool
    }

    /// How long a link is kept. A lesser copy's for an hour only: the add-on may have a better one later.
    static let losslessKept: TimeInterval = 24 * 3600
    static let lesserKept: TimeInterval = 3600
    static let most = 200

    private let file: URL?
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var links: [String: Link] = [:]
    private let writing = DispatchQueue(label: "com.music.bitchord.addon-links", qos: .utility)

    init(file: URL?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.file = file
        self.now = now
        guard let file, let data = try? Data(contentsOf: file),
              let stored = try? JSONDecoder().decode([String: Link].self, from: data) else { return }
        links = stored.filter { Self.isFresh($0.value, at: now()) }
        if !links.isEmpty { SourcesLog.d("\(links.count) add-on link(s) found in the last day are still on the phone") }
    }

    func link(for request: String) -> Link? {
        lock.withLock { links[Self.fingerprint(request)] }.flatMap { Self.isFresh($0, at: now()) ? $0 : nil }
    }

    func keep(_ stream: AddonStream, lossless: Bool, for request: String) {
        change { links in
            links = links.filter { Self.isFresh($0.value, at: now()) }
            if links.count >= Self.most, let oldest = links.min(by: { $0.value.at < $1.value.at }) { links[oldest.key] = nil }
            links[Self.fingerprint(request)] = Link(stream: stream, at: now(), lossless: lossless)
        }
    }

    func drop(request: String) {
        change { $0[Self.fingerprint(request)] = nil }
    }

    /// Forgets a link by where it leads: it was handed to the player and wouldn't play.
    func drop(link: URL) {
        change { links in links = links.filter { $0.value.stream.url != link.absoluteString && !$0.value.stream.urls.contains(link.absoluteString) } }
    }

    /// Forgets the lesser copies': the listener asked for a better one.
    func dropLesser() {
        change { links in links = links.filter { $0.value.lossless } }
    }

    private func change(_ edit: (inout [String: Link]) -> Void) {
        let changed: [String: Link] = lock.withLock {
            edit(&links)
            return links
        }
        guard let file else { return }
        writing.async {
            let encoder = JSONEncoder()
            // One add-on stating an endless sample rate must not stop the rest from being saved.
            encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
            guard let data = try? encoder.encode(changed) else { return }
            try? data.write(to: file, options: .atomic)
        }
    }

    private static func isFresh(_ link: Link, at now: Date) -> Bool {
        let age = now.timeIntervalSince(link.at)
        // One that says when it runs out isn't tried after that (Muzo Data's: about four hours).
        if let ends = statedEnd(link.stream.url), ends.timeIntervalSince(now) < 60 { return false }
        return age >= 0 && age < (link.lossless ? losslessKept : lesserKept)
    }

    /// When a signed link says it stops working, in its `exp` parameter (Unix seconds).
    static func statedEnd(_ link: String) -> Date? {
        guard let raw = URLComponents(string: link)?.queryItems?.first(where: { $0.name == "exp" })?.value,
              let seconds = TimeInterval(raw), seconds > 1_600_000_000, seconds < 4_000_000_000 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    static func fingerprint(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// For the player: a link an add-on gave that turned out not to play.
public enum KeptAddonLinks {
    public static func forget(_ link: URL) { AddonLinks.shared.drop(link: link) }
}
