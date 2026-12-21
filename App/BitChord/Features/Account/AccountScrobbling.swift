import AuthenticationServices
import BitChordCore
import CryptoKit
import Foundation
import Integrations
import UIKit

/// The decisions behind AccountAndScrobblingScreen.kt's rows, apart from the view so they can be
/// tested: what each row says, what its switch does, and what signing in or out of Last.fm writes.
@MainActor
enum AccountScrobbling {
    /// What the ListenBrainz switch does when flipped: enabling it without a token opens the token
    /// alert instead of turning on a scrobbler that can't send anything.
    enum SwitchOutcome: Equatable {
        case set(Bool)
        case openLogin
    }

    static func listenBrainzSwitch(to checked: Bool, settings: AppSettings) -> SwitchOutcome {
        checked && settings.listenBrainzToken.isBlankText ? .openLogin : .set(checked)
    }

    /// Same rule for Last.fm: no session key means the sign-in alert.
    static func lastfmSwitch(to checked: Bool, settings: AppSettings) -> SwitchOutcome {
        checked && settings.lastfmSessionKey.isBlankText ? .openLogin : .set(checked)
    }

    static func listenBrainzConnected(_ settings: AppSettings) -> Bool {
        settings.listenBrainzEnabled && !settings.listenBrainzToken.isBlankText
    }

    static func lastfmSignedIn(_ settings: AppSettings) -> Bool {
        !settings.lastfmSessionKey.isBlankText
    }

    /// Last.fm's sub-rows and the timing group show only while it is on and signed in.
    static func lastfmActive(_ settings: AppSettings) -> Bool {
        settings.lastfmEnabled && lastfmSignedIn(settings)
    }

    static func listenBrainzSubtitle(_ settings: AppSettings) -> String {
        listenBrainzConnected(settings) ? L10n.connected : L10n.enterTokenToEnable
    }

    static func lastfmSubtitle(_ settings: AppSettings) -> String {
        lastfmSignedIn(settings) ? L10n.signedInAs(settings.lastfmUsername) : L10n.tapToSignIn
    }

    /// The Discord row's subtitle under "Rich presence".
    static func discordSubtitle(_ settings: AppSettings) -> String {
        if settings.discordToken.isEmpty { return L10n.tapToConnect }
        if !settings.discordRpcEnabled { return L10n.connectedPresenceOff }
        if !settings.discordUsername.isEmpty { return L10n.sharingAs(settings.discordUsername) }
        return L10n.sharingListens
    }

    /// Tapping the Last.fm row: signed in, it signs out (everything Last.fm is cleared and switched
    /// off); signed out, it asks for the login. Returns whether the login should open.
    static func tapLastfmRow(settings: AppSettings) -> Bool {
        guard lastfmSignedIn(settings) else { return true }
        settings.lastfmSessionKey = ""
        settings.lastfmUsername = ""
        settings.lastfmEnabled = false
        settings.lastfmScrobbleEnabled = false
        settings.lastfmNowPlaying = false
        return false
    }

    /// A successful Last.fm login: stores session details and enables Last.fm scrobbling + now playing.
    static func didSignInToLastfm(_ session: LastFMSessionInfo, settings: AppSettings) {
        settings.lastfmSessionKey = session.sessionKey
        settings.lastfmUsername = session.username
        settings.lastfmEnabled = true
        settings.lastfmScrobbleEnabled = true
        settings.lastfmNowPlaying = true
    }

    /// Saves optional user-supplied Last.fm / Libre.fm API key, shared secret, and custom endpoint.
    static func saveLastfmConfig(apiKey: String, secret: String, endpoint: String, settings: AppSettings) throws {
        let trimmedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedEndpoint = trimmedEndpoint.isEmpty ? "" : try LastFMConfiguration.normalizeEndpoint(trimmedEndpoint)
        settings.lastfmApiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.lastfmSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.lastfmEndpoint = normalizedEndpoint
    }

    /// What a failed login says: actionable setup text for missing API credentials, else Last.fm's
    /// own message, else the error's description, else "Login failed".
    static func loginErrorMessage(_ error: Error) -> String {
        if let lastfm = error as? LastFMError {
            if lastfm.code == LastFMError.missingCredentials.code {
                return "Enter your Last.fm API Key and Shared Secret (from last.fm/api/account/create)."
            }
            if !lastfm.message.isBlankText { return lastfm.message }
        }
        let described = (error as NSError).localizedDescription
        return described.isBlankText ? L10n.loginFailed : described
    }

    /// The live Last.fm password sign-in: resolves the effective key/secret/endpoint dynamically on submit
    /// so credentials saved in the login prompt take effect immediately.
    static func liveLastfmSignIn(settings: AppSettings) -> (String, String) async throws -> LastFMSessionInfo {
        { username, password in
            do {
                let configuration = await MainActor.run { LastFMConfiguration.resolved(settings: settings) }
                guard configuration.isConfigured else {
                    throw LastFMError.missingCredentials
                }
                let client = LastFMClient(configuration: configuration, session: BitChordHTTP.session)
                return try await client.fetchMobileSession(username: username, password: password)
            } catch {
                TrackLog.w("Scrobbling", "Last.fm mobile session sign-in failed", error: error)
                throw error
            }
        }
    }

    /// Bind this browser attempt to a random verifier that never appears in the callback URL.
    static func managedSignIn() async throws -> LastFMSessionInfo {
        do {
            guard let relay = LastFMRelay.url,
                  var parts = URLComponents(url: relay, resolvingAgainstBaseURL: false) else {
                throw LastFMError.missingCredentials
            }
            let verifier = SymmetricKey(size: .bits256).withUnsafeBytes { bytes in
                bytes.map { String(format: "%02x", $0) }.joined()
            }
            let challenge = SHA256.hash(data: Data(verifier.utf8)).map { String(format: "%02x", $0) }.joined()
            parts.queryItems = [URLQueryItem(name: "challenge", value: challenge)]
            guard let url = parts.url else { throw LastFMError.missingCredentials }
            let result = try await openWebAuthSession(url: url, callbackScheme: "bitchord")
            guard result.scheme == "bitchord", result.host == "lastfm-auth", result.path.isEmpty,
                  let items = URLComponents(url: result, resolvingAgainstBaseURL: false)?.queryItems else {
                throw URLError(.badServerResponse)
            }
            if items.contains(where: { $0.name == "error" && $0.value == "denied" }) {
                throw CancellationError()
            }
            guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
                throw LastFMError(code: 11, message: L10n.tr("lastfm_unavailable"))
            }
            return try await LastFMRelay.exchange(code: code, verifier: verifier)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            TrackLog.w("Scrobbling", "Managed Last.fm sign-in failed")
            throw error
        }
    }

    /// Opens Last.fm's web authorization flow via `ASWebAuthenticationSession` and exchanges the callback
    /// token for a session key. Supports accounts using Google/Apple sign-in or 2FA.
    static func liveLastfmBrowserSignIn(settings: AppSettings) -> () async throws -> LastFMSessionInfo {
        {
            do {
                let configuration = await MainActor.run { LastFMConfiguration.resolved(settings: settings) }
                guard configuration.isConfigured else {
                    throw LastFMError.missingCredentials
                }
                guard let callbackURL = URL(string: "bitchord://lastfm-auth") else {
                    throw LastFMError(code: -1, message: "Invalid Last.fm callback URL.")
                }
                let client = LastFMClient(configuration: configuration, session: BitChordHTTP.session)
                guard let authURL = await client.webAuthorizationURL(callbackURL: callbackURL) else {
                    throw LastFMError.missingCredentials
                }
                let returnedURL = try await openWebAuthSession(url: authURL, callbackScheme: "bitchord")
                guard returnedURL.host == callbackURL.host, returnedURL.path == callbackURL.path else {
                    throw URLError(.badServerResponse)
                }
                let token = URLComponents(url: returnedURL, resolvingAgainstBaseURL: false)?
                    .queryItems?
                    .first(where: { $0.name == "token" })?
                    .value?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !token.isEmpty else {
                    throw LastFMError(code: -1, message: "Last.fm authorization did not return a token.")
                }
                return try await client.fetchSession(token: token)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                TrackLog.w("Scrobbling", "Last.fm browser sign-in failed", error: error)
                throw error
            }
        }
    }

    private static func openWebAuthSession(url: URL, callbackScheme: String) async throws -> URL {
        let anchor = LastfmWebAuthAnchor()
        var activeSession: ASWebAuthenticationSession?
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callbackURL, error in
                _ = anchor
                _ = activeSession
                activeSession = nil
                if let asError = error as? ASWebAuthenticationSessionError, asError.code == .canceledLogin {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let callbackURL else {
                    continuation.resume(throwing: LastFMError(code: -1, message: "Last.fm authorization failed to return to BitChord."))
                    return
                }
                continuation.resume(returning: callbackURL)
            }
            session.presentationContextProvider = anchor
            session.prefersEphemeralWebBrowserSession = false
            activeSession = session
            if !session.start() {
                activeSession = nil
                TrackLog.w("Scrobbling", "ASWebAuthenticationSession failed to start for Last.fm OAuth")
                continuation.resume(throwing: LastFMError(code: -1, message: "Could not open Last.fm sign-in page."))
            }
        }
    }

    // MARK: Timing sliders (Android SliderRow ranges and steps)

    /// Minimum song duration: 15–120 s. Android's 20 steps split the range into 21 intervals.
    static let minDurationRange: ClosedRange<Double> = 15...120
    static let minDurationStep: Double = (120 - 15) / 21
    /// Scrobble at this share of the track: 10–100 %, in tens.
    static let delayPercentRange: ClosedRange<Double> = 0.1...1.0
    static let delayPercentStep: Double = 0.1
    /// …or after this many seconds: 30–300 s, in tens.
    static let maxDelayRange: ClosedRange<Double> = 30...300
    static let maxDelayStep: Double = 10

    static func percentLabel(_ fraction: Float) -> String { "\(Int((fraction * 100).rounded()))%" }
    static func secondsLabel(_ seconds: Int) -> String { "\(seconds)s" }
}

@MainActor
private final class LastfmWebAuthAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}

extension String {
    /// Empty or only whitespace (Kotlin's `isBlank`).
    fileprivate var isBlankText: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
