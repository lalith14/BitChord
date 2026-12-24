// Obtains a provider-issued addon URL on demand and scopes all client caches to its lifetime.
import Foundation
import BitChordCore

public actor AddonRenewal {
    private let id: UUID
    private let draft: String?
    nonisolated let active = LockedBox<AddonClient?>(nil)
    private var refreshAt = Date.distantPast
    private var flight: Task<Result<AddonClient, Error>, Never>?
    private var retryAt = Date.distantPast
    private var stopped = false

    public init(link: String) {
        id = UUID()
        draft = link.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    init(id: UUID) {
        self.id = id
        draft = nil
    }

    private static func key(_ id: UUID) -> String { "addon.renewal." + id.uuidString }

    public static func savedLink(for config: SourceConfig) throws -> String {
        guard let id = config.renewalID else { return "" }
        return try read(id)
    }

    private static func read(_ id: UUID) throws -> String {
        guard let link = try KeychainStore().string(forKey: key(id)) else {
            throw AddonError.rejected("Re-enter the provider’s renewal URL.")
        }
        return link
    }

    nonisolated func save() throws -> UUID {
        guard let draft, Self.validLink(draft) else { throw Self.invalidLink }
        try KeychainStore().setString(draft, forKey: Self.key(id))
        return id
    }

    static func remove(_ id: UUID) {
        do { try KeychainStore().removeValue(forKey: key(id)) }
        catch { SourcesLog.w("Could not remove the addon renewal credential") }
    }

    private static let invalidLink = AddonError.rejected("Enter an HTTPS renewal URL from the addon provider.")
    private static let invalidResponse = AddonError.rejected("The provider didn’t return a valid, unexpired HTTPS addon URL.")

    public static func validLink(_ raw: String) -> Bool {
        guard let url = URL(string: raw, encodingInvalidCharacters: false),
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.fragment == nil, AddonAddress.issue(for: url) == nil else { return false }
        return true
    }

    // Only a refusal from the addon itself can trigger a second attempt.
    struct Refusal: LocalizedError {
        let reason: AddonError
        var errorDescription: String? { reason.localizedDescription }
    }

    func run<T: Sendable>(sourceID: String, environment: SourceEnvironment,
                          _ action: @Sendable (AddonClient) async -> Result<T, Error>) async -> Result<T, Error> {
        do {
            var client = try await current(sourceID, environment)
            var retried = false
            while true {
                try Task.checkCancellation()
                let answer = await action(client)
                guard !stopped, !Task.isCancelled else { throw CancellationError() }
                guard case .failure(let refusal as Refusal) = answer else {
                    // A slower response from a superseded URL must not re-populate current rows.
                    guard active.value === client else { throw CancellationError() }
                    return answer
                }
                if active.value === client {
                    active.value = nil
                    if retried { retryAt = Date().addingTimeInterval(30) }
                }
                guard !retried else { return .failure(refusal.reason) }
                retried = true
                client = try await current(sourceID, environment)
            }
        } catch {
            if !(error is CancellationError) { SourcesLog.w("Addon URL renewal failed") }
            return .failure(error)
        }
    }

    private struct Lease: Sendable {
        let client: AddonClient
        let refreshAt: Date
    }

    private func current(_ sourceID: String, _ environment: SourceEnvironment) async throws -> AddonClient {
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        if let client = active.value, refreshAt > Date() { return client }
        guard Date() >= retryAt else {
            throw AddonError.unavailable("URL renewal failed. Try again in 30 seconds.")
        }
        if let flight { return try await SharedCalls<AddonClient>.wait(for: flight).get() }
        active.value = nil
        let task = Task { () -> Result<AddonClient, Error> in
            defer { flight = nil }
            do {
                let link = try draft ?? Self.read(id)
                let session = try AddonProxyStore.shared.session(for: sourceID) ?? environment.session
                let lease = try await withDeadline(AddonClient.callTimeout) {
                    try await Self.fetch(link, session, sourceID, environment)
                }
                try Task.checkCancellation()
                active.value = lease.client
                refreshAt = lease.refreshAt
                return .success(lease.client)
            } catch {
                if error is CancellationError { return .failure(error) }
                retryAt = Date().addingTimeInterval(30)
                SourcesLog.w("Could not obtain a fresh addon URL")
                if error is AddonError { return .failure(error) }
                return .failure(AddonError.unavailable("Couldn’t renew the addon URL. Check the provider link and connection."))
            }
        }
        flight = task
        // A cancelled playback race can leave at once without cancelling a download's waiter.
        return try await SharedCalls<AddonClient>.wait(for: task).get()
    }

    func stop() async {
        stopped = true
        flight?.cancel()
        flight = nil
        await active.take()?.clear()
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func fetch(_ link: String, _ session: URLSession, _ sourceID: String,
                              _ environment: SourceEnvironment) async throws -> Lease {
        guard validLink(link), let url = URL(string: link) else { throw invalidLink }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: AddonClient.callTimeout)
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue(BitChordHTTP.UserAgent.addon, forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects())
        guard let http = response as? HTTPURLResponse else { throw invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw AddonClient.httpError(status: http.statusCode, response: http)
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 16_384 else { throw invalidResponse }
            data.append(byte)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = (json["manifestUrl"] ?? json["addonUrl"] ?? json["baseUrl"]) as? String,
              validLink(raw), URL(string: raw)?.query == nil else { throw invalidResponse }
        let now = Date()
        var expiry = Date.distantFuture
        if let value = json["expiresIn"] {
            guard let seconds = number(value), seconds > 0 else { throw invalidResponse }
            expiry = now.addingTimeInterval(seconds)
        }
        if let value = json["expiresAt"] {
            let date: Date
            if let timestamp = number(value) {
                date = Date(timeIntervalSince1970: timestamp > 1e11 ? timestamp / 1000 : timestamp)
            } else if let text = value as? String,
                      let parsed = (try? Date(text, strategy: .iso8601)) ??
                                   (try? Date(text, strategy: .iso8601.time(includingFractionalSeconds: true))) {
                date = parsed
            } else { throw invalidResponse }
            expiry = min(expiry, date)
        }
        let lifetime = expiry.timeIntervalSince(now)
        guard lifetime >= 1 else { throw invalidResponse }
        let client = AddonClient(baseUrl: raw, session: environment.session, sourceID: sourceID, leased: true,
                                 remembers: environment.remembersAddons) {
            await environment.atmosWanted()
        }
        return Lease(client: client, refreshAt: expiry.addingTimeInterval(-min(30, lifetime / 10)))
    }

    private static func number(_ value: Any) -> Double? {
        if let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
        guard let n = Double(String(describing: value)), n.isFinite else { return nil }
        return n
    }
}
