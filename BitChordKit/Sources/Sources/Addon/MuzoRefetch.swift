import BitChordCore
import Foundation

/// Asks Muzo Data to download a song again when its copy is missing or won't open. Muzo offers this
/// itself (`/api/v1/refetch` in its docs: open, no key, no credits). Once a day per song at most, and
/// only for an add-on on Muzo's own server; all that is sent is the YouTube id Muzo was asked for.
final class MuzoRefetch: @unchecked Sendable {
    static let shared = MuzoRefetch(defaults: .standard)
    static let again: TimeInterval = 24 * 3600
    static let most = 500

    private let defaults: UserDefaults?
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var asked: [String: Date]

    init(defaults: UserDefaults?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        asked = defaults?.dictionary(forKey: Self.key) as? [String: Date] ?? [:]
    }

    static func isMuzo(_ config: SourceConfig?) -> Bool {
        guard let host = config.flatMap({ URL(string: $0.baseUrl)?.host() })?.lowercased() else { return false }
        return host == "kouzu.in" || host.hasSuffix(".kouzu.in")
    }

    static func isVideoId(_ id: String) -> Bool {
        id.utf8.count == 11 && id.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 95
        }
    }

    /// Whether `id` is due to be asked for, marking it so.
    func claim(_ id: String) -> Bool {
        let at = now()
        return lock.withLock {
            asked = asked.filter { (0..<Self.again).contains(at.timeIntervalSince($0.value)) }
            guard asked[id] == nil, asked.count < Self.most else { return false }
            asked[id] = at
            defaults?.set(asked, forKey: Self.key)
            return true
        }
    }

    private func release(_ id: String) {
        lock.withLock {
            asked[id] = nil
            defaults?.set(asked, forKey: Self.key)
        }
    }

    /// Returns at once; nothing that plays waits for it.
    func ask(for id: String, title: String, because reason: String, source: MusicSource, session fallback: URLSession) {
        guard Self.isMuzo(source.config), Self.isVideoId(id), claim(id),
              let url = URL(string: "https://data.kouzu.in/api/v1/refetch?id=\(id)") else { return }
        let sourceId = source.configId
        Task.detached(priority: .utility) { [self] in
            do {
                let session = try AddonProxyStore.shared.session(for: sourceId) ?? fallback
                var request = URLRequest(url: url)
                request.timeoutInterval = 15
                request.setValue(BitChordHTTP.UserAgent.addon, forHTTPHeaderField: "User-Agent")
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let words = AddonClient.words(in: data).map { ": \($0)" } ?? ""
                SourcesLog.i("asked Muzo to download '\(title)' (\(id)) again, as \(reason); it answered HTTP \(status)\(words)")
                if !(200..<300).contains(status) { release(id) }
            } catch {
                release(id)
                SourcesLog.d("couldn't ask Muzo to download '\(title)' (\(id)) again: \(error.localizedDescription)")
            }
        }
    }

    private static let key = "sources.muzoRefetch.v1"
}
