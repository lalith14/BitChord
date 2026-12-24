// Manages Spotify's read-only OAuth authorization, Keychain session and PKCE token renewal.

import BitChordCore
import CryptoKit
import Foundation
import Observation
import Security

@MainActor
@Observable
public final class SpotifyAccount {
    public enum Failure: Error {
        case configuration, authorization, expired, unavailable, storage, restricted
    }

    private struct Session: Codable {
        let clientID: String
        let access: String
        let refresh: String
        let expiresAt: Date
    }

    private struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Int
        let token_type: String
        let scope: String?
    }

    private static let key = "spotify.oauth.session"
    private static let pendingRemoval = key + ".pendingRemoval"
    private static let scopes = ["playlist-read-private", "playlist-read-collaborative", "user-library-read"]
    private let store = KeychainStore()
    private let librarySession = URLSession(configuration: .ephemeral)
    private let host: String
    private let apiHost: String
    public let callbackScheme: String
    public let configuredClientID: String?
    public private(set) var failure: Failure?
    public private(set) var isSessionOnly = false
    public private(set) var authorizing = false
    private var session: Session?
    @ObservationIgnored private var retryRestore = false
    @ObservationIgnored private var refreshTask: Task<String, Error>?
    @ObservationIgnored private var generation = 0

    public var connected: Bool { session != nil }
    /// Remains stable during access token rotation. Pages from different logins must never mix.
    public var sessionID: Int? { connected ? generation : nil }

    public var redirectURI: String {
        var components = URLComponents()
        components.scheme = callbackScheme
        components.host = "callback"
        return components.string ?? ""
    }

    public init() {
        func setting(_ name: String) -> String? {
            guard let value = Bundle.main.object(forInfoDictionaryKey: name) as? String else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty || trimmed.hasPrefix("$(") ? nil : trimmed
        }
        host = setting("SPOTIFY_ACCOUNTS_HOST") ?? ""
        apiHost = setting("SPOTIFY_API_HOST") ?? ""
        callbackScheme = setting("SPOTIFY_CALLBACK_SCHEME") ?? ""
        configuredClientID = Self.clientID(ProcessInfo.processInfo.environment["SPOTIFY_CLIENT_ID"] ?? "")
            ?? setting("SPOTIFY_CLIENT_ID").flatMap(Self.clientID)
        restore()
    }

    /// A Spotify application identifier is public. Never accept a URL, cookie or compound credential.
    public static func clientID(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count == 32, value.allSatisfy(\.isHexDigit) else { return nil }
        return value
    }

    private func restore() {
        do {
            retryRestore = false
            // A sign-out or newer login may have superseded an inaccessible token.
            // Never restore that older account when the device unlocks.
            if UserDefaults.standard.bool(forKey: Self.pendingRemoval) {
                try persist(nil)
                return
            }
            let data = try store.data(forKey: Self.key)
            session = try data.map { try JSONDecoder().decode(Session.self, from: $0) }
            failure = nil
        } catch let error as KeychainError where error.isUnavailable {
            retryRestore = true
            DebugLog.w("SpotifyAccount", "Keychain unavailable, deferring account restore")
        } catch {
            failure = .storage
            DebugLog.w("SpotifyAccount", "Could not restore Spotify account from Keychain")
        }
    }

    private func persist(_ value: Session?) throws {
        do {
            let data = try value.map { try JSONEncoder().encode($0) }
            let stored = try store.setDataIfAvailable(data, forKey: Self.key)
            if stored {
                UserDefaults.standard.removeObject(forKey: Self.pendingRemoval)
            } else {
                // This marker contains no credentials. Tokens stay in the live session only.
                UserDefaults.standard.set(true, forKey: Self.pendingRemoval)
            }
            retryRestore = false
            isSessionOnly = value != nil && !stored
            session = value
            failure = nil
        } catch {
            failure = .storage
            DebugLog.w("SpotifyAccount", "Could not update Spotify account in Keychain")
            throw Failure.storage
        }
    }

    public func disconnect() {
        generation += 1
        refreshTask?.cancel()
        refreshTask = nil
        do {
            try persist(nil)
        } catch {
            DebugLog.w("SpotifyAccount", "Could not disconnect Spotify")
        }
    }

    public func signIn(
        clientID input: String, open: @MainActor (URL, String) async throws -> URL
    ) async {
        guard !authorizing, !connected else { return }
        authorizing = true
        failure = nil
        defer { authorizing = false }
        let attempt = generation
        do {
            guard let id = Self.clientID(input), !callbackScheme.isEmpty, !redirectURI.isEmpty, !apiHost.isEmpty else {
                throw Failure.configuration
            }
            let verifier = try Self.randomString()
            let state = try Self.randomString()
            let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
            let authorize = try endpoint("/authorize").appending(queryItems: [
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "client_id", value: id),
                URLQueryItem(name: "redirect_uri", value: redirectURI),
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "scope", value: Self.scopes.joined(separator: " "))
            ])
            let callback = try await open(authorize, callbackScheme)
            try Task.checkCancellation()
            guard attempt == generation else { return }
            let code = try authorizationCode(callback, state: state)
            let value = try await exchange(clientID: id, fields: [
                "grant_type": "authorization_code", "code": code,
                "redirect_uri": redirectURI, "code_verifier": verifier
            ])
            try Task.checkCancellation()
            guard attempt == generation else { return }
            try persist(value)
        } catch is CancellationError {
            return
        } catch {
            guard attempt == generation, !Task.isCancelled else { return }
            failure = error as? Failure ?? .unavailable
            DebugLog.w("SpotifyAccount", "Spotify authorization did not complete")
        }
    }

    private func authorizationCode(_ callback: URL, state: String) throws -> String {
        guard var parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              let items = parts.queryItems else { throw Failure.authorization }
        parts.query = nil
        let codes = items.filter { $0.name == "code" }
        guard parts.string == redirectURI,
              items.filter({ $0.name == "state" }).map(\.value) == [state],
              !items.contains(where: { $0.name == "error" }),
              codes.count == 1, let code = codes.first?.value, !code.isEmpty else {
            throw Failure.authorization
        }
        return code
    }

    /// Called on foreground and before library requests. Concurrent callers share one token rotation.
    public func validAccessToken(replacing rejected: String? = nil) async throws -> String {
        do {
            guard let current = session else { throw Failure.expired }
            if let refreshTask { return try await refreshTask.value }
            if current.access != rejected, current.expiresAt.timeIntervalSinceNow > 60 { return current.access }
            let revision = generation
            let task = Task<String, Error> {
                do {
                    let next = try await exchange(clientID: current.clientID, fields: [
                        "grant_type": "refresh_token", "refresh_token": current.refresh
                    ])
                    try Task.checkCancellation()
                    guard revision == generation else { throw CancellationError() }
                    try persist(next)
                    return next.access
                } catch {
                    guard generation == revision, !Task.isCancelled else { throw CancellationError() }
                    if case Failure.expired = error {
                        try persist(nil)
                        generation += 1
                        refreshTask = nil
                        failure = .expired
                    } else {
                        failure = error as? Failure ?? .unavailable
                    }
                    DebugLog.w("SpotifyAccount", "Spotify session renewal failed")
                    throw error
                }
            }
            refreshTask = task
            defer { if revision == generation { refreshTask = nil } }
            return try await task.value
        } catch {
            if !(error is CancellationError) { DebugLog.d("SpotifyAccount", "No current Spotify authorization") }
            throw error
        }
    }

    /// Fetch a library page at the configured Web API host. Never forward authorization to
    /// redirects or use a server-supplied pagination URL. Retry an early rejection only once.
    public func libraryPage(path: String, offset: Int?, sessionID expected: Int) async throws -> Data {
        do {
            var parts = URLComponents()
            parts.scheme = "https"
            parts.host = apiHost
            parts.path = "/v1/" + path
            if let offset {
                parts.queryItems = [URLQueryItem(name: "limit", value: "50"),
                                    URLQueryItem(name: "offset", value: String(offset))]
            }
            guard !apiHost.isEmpty, let url = parts.url else { throw Failure.configuration }
            var rejected: String?
            for _ in 0..<2 {
                try Task.checkCancellation()
                guard sessionID == expected else { throw CancellationError() }
                let access = try await validAccessToken(replacing: rejected)
                guard sessionID == expected else { throw CancellationError() }
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
                request.httpShouldHandleCookies = false
                request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
                let (data, response) = try await librarySession.data(for: request, delegate: TokenRequestDelegate())
                try Task.checkCancellation()
                guard sessionID == expected else { throw CancellationError() }
                switch (response as? HTTPURLResponse)?.statusCode {
                case 200: return data
                case 401 where rejected == nil: rejected = access
                case 401:
                    guard session?.access == access, refreshTask == nil else { throw Failure.unavailable }
                    try persist(nil)
                    generation += 1
                    failure = .expired
                    throw Failure.expired
                case 403, 404: throw Failure.restricted
                default: throw Failure.unavailable
                }
            }
            throw Failure.unavailable
        } catch {
            if !(error is CancellationError) { DebugLog.w("SpotifyAccount", "Library request did not complete") }
            throw error
        }
    }

    public func refreshIfNeeded() {
        guard !authorizing, refreshTask == nil else { return }
        if !connected, retryRestore || failure == .storage || UserDefaults.standard.bool(forKey: Self.pendingRemoval) {
            restore()
        }
        guard let session else { return }
        if isSessionOnly {
            do { try persist(session) }
            catch { DebugLog.w("SpotifyAccount", "Could not persist the current Spotify session") }
        }
        Task {
            do {
                _ = try await validAccessToken()
            } catch {
                if !(error is CancellationError) { DebugLog.d("SpotifyAccount", "Refresh deferred") }
            }
        }
    }

    private func endpoint(_ path: String) throws -> URL {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.path = path
        guard !host.isEmpty, let url = parts.url else { throw Failure.configuration }
        return url
    }

    private func exchange(clientID: String, fields: [String: String]) async throws -> Session {
        do {
            var request = URLRequest(url: try endpoint("/api/token"), timeoutInterval: 25)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var form = fields
            form["client_id"] = clientID
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            request.httpBody = Data(try form.map { key, value in
                guard let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) else {
                    throw Failure.authorization
                }
                return "\(key)=\(encoded)"
            }.joined(separator: "&").utf8)
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.data(for: request, delegate: TokenRequestDelegate())
            guard let http = response as? HTTPURLResponse else { throw Failure.unavailable }
            guard http.statusCode == 200 else {
                let reason = try? JSONDecoder().decode([String: String].self, from: data)["error"]
                if reason == "invalid_grant", fields["refresh_token"] != nil { throw Failure.expired }
                if reason == "invalid_client" { throw Failure.configuration }
                throw http.statusCode == 400 ? Failure.authorization : Failure.unavailable
            }
            let reply = try JSONDecoder().decode(TokenResponse.self, from: data)
            guard reply.token_type.lowercased() == "bearer", !reply.access_token.isEmpty, reply.expires_in > 0,
                  let refresh = reply.refresh_token ?? fields["refresh_token"], !refresh.isEmpty else {
                throw Failure.authorization
            }
            if let scope = reply.scope, !Set(Self.scopes).isSubset(of: scope.split(separator: " ").map(String.init)) {
                throw Failure.authorization
            }
            return Session(clientID: clientID, access: reply.access_token, refresh: refresh,
                           expiresAt: Date().addingTimeInterval(TimeInterval(reply.expires_in)))
        } catch {
            if !Task.isCancelled { DebugLog.d("SpotifyAccount", "Token exchange failed") }
            throw error
        }
    }

    private static func randomString() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw Failure.unavailable
        }
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// Authorization codes and refresh tokens must stay at the configured token endpoint.
private final class TokenRequestDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
