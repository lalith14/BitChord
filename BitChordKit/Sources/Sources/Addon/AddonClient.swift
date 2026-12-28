import Foundation
import BitChordCore

// Ports data/sources/addon/AddonClient.kt.

/// Why an addon call didn't produce an answer. The split mirrors ``SourceHealth``: a rejection is
/// something retrying won't fix, unavailability is a server having a bad minute, and not-found is
/// the protocol's way of saying "I don't hold that" — a miss, not a fault.
public enum AddonError: LocalizedError, Hashable, Sendable {
    /// The server explicitly challenged the app with WWW-Authenticate: BitChord.
    case verificationRequired
    /// Android `AddonException`: the addon or its URL is wrong in a way retrying won't fix.
    case rejected(String)
    /// Android `AddonUnavailable`: down or overloaded. Worth asking again next track.
    case unavailable(String)
    case rateLimited
    /// Android `AddonNotFound`: the addon answered and does not have what was asked for.
    case notFound

    public var errorDescription: String? {
        switch self {
        case .verificationRequired: return AddonClient.bitChordAuthUnsupportedReason
        case .rejected(let reason), .unavailable(let reason): return reason
        case .rateLimited: return "This addon is rate limiting BitChord"
        case .notFound: return "Not held by this addon"
        }
    }
}

/// One addon server, and every question the app knows how to ask it.
///
/// Three endpoints, all GETs returning JSON. One instance is held per configured source, so the
/// manifest and the answers shaped by it survive across tracks; everything goes through
/// ``SharedCalls`` so a caller that gives up (the resolver races sources and cancels the losers)
/// doesn't waste a request that already reached somebody's server.
final class AddonClient: @unchecked Sendable {
    /// Where this addon lives, with `/manifest.json` and trailing slashes off.
    let baseUrl: String

    private let leased: Bool
    private let session: URLSession
    private let sourceID: String?
    private let atmosWanted: @Sendable () async -> Bool
    private let manifests: SharedCalls<AddonManifest>
    private let searches: SharedCalls<AddonSearchResponse>
    private let streams: SharedCalls<AddonStream>

    /// When this addon may be spoken to again after a 429 (see ``AddonRest``). Per addon, not per
    /// request: a 429 is a statement about the server, so a search drawing one holds back the stream
    /// lookup queued behind it too, and the addon gets the quiet it asked for.
    private let rests: AddonRest
    private let credits: AddonCredits
    private let restName: String
    private let logName: String
    private let quietLock = NSLock()
    /// Until when an addon that keeps not answering is left alone (see ``noteTrouble(_:)``), and how
    /// many calls in a row have failed that way.
    private var downUntil: Date = .distantPast
    private var troubles = 0
    /// Until when a wait of a few seconds, stated by the addon itself, holds every call to it.
    private var briefWaitUntil: Date = .distantPast
    private var saidNoCredits = false
    /// What `/stream` answered before, by the address asked.
    private let links: AddonLinks
    /// Learned when an endpoint rejects requests with `401` + `WWW-Authenticate: BitChord`.
    private var authRejected = false
    /// The derived request parameters, per tier, with when they were derived. See `settings(for:)`.
    private var settingsMemo: [String: (at: Date, params: [(String, String)])] = [:]
    /// Long enough to cover one resolve's burst of settings calls, short enough that a fresh
    /// manifest (new TTL) is picked up on the very next look.
    private static let settingsMemoLifetime: TimeInterval = 1

    var learnedAuthRejection: Bool {
        quietLock.withLock { authRejected }
    }

    init(
        baseUrl rawBaseUrl: String,
        session: URLSession,
        sourceID: String? = nil,
        leased: Bool = false,
        remembers: Bool = false,
        atmosWanted: @escaping @Sendable () async -> Bool
    ) {
        baseUrl = Self.normalizeBase(rawBaseUrl)
        self.session = session
        self.sourceID = sourceID
        self.leased = leased
        self.atmosWanted = atmosWanted
        let rest = remembers ? AddonRest.shared : AddonRest(defaults: nil)
        let name = AddonRest.name(source: sourceID, base: Self.normalizeBase(rawBaseUrl))
        rests = rest
        credits = remembers ? .shared : AddonCredits(defaults: nil)
        restName = name
        links = remembers ? AddonLinks.shared : AddonLinks(file: nil)
        // Told apart by id: two accounts of one add-on share its address.
        let known = sourceID.map { String($0.prefix(8)) } ?? Self.redact(Self.normalizeBase(rawBaseUrl))
        logName = known
        if let until = rest.takeCarriedOver(name) {
            SourcesLog.i("addon \(known) asked, before the app was closed, to be left alone until "
                + "\(Self.clock(until)); still leaving it alone")
        }
        let log: @Sendable (String) -> Void = { SourcesLog.d($0) }
        manifests = SharedCalls(ttl: Self.manifestTTL, log: log)
        searches = SharedCalls(ttl: Self.searchTTL, log: log)
        streams = SharedCalls(ttl: Self.streamTTL, log: log)
    }

    // MARK: Manifest

    /// What the addon says it is, or a failure explaining why it can't be used.
    ///
    /// Strict about two things: an addon with no `id` can't be stored or told apart from another,
    /// and one that can't be searched can't take a track from a query to audio. Failing here means
    /// the Sources screen can say so while the user is still looking at the URL they pasted.
    func manifest() async -> Result<AddonManifest, Error> {
        let base = baseUrl
        return await manifests.get(base, describe: { "▶ addon manifest(\(Self.redact(base)))" }) { [self] in
            let fetched: Result<AddonManifest, Error> = await fetch(Self.manifestURL(base), as: AddonManifest.self)
            switch fetched {
            case .success(let manifest):
                if manifest.id.nonBlank == nil {
                    return .failure(AddonError.rejected("That URL answered, but not with an addon manifest"))
                }
                if !manifest.isPlayable {
                    let declared = manifest.resources.joined(separator: ", ")
                    return .failure(AddonError.rejected("This addon declares \(declared) — BitChord needs search"))
                }
                return .success(manifest)
            case .failure(AddonError.notFound):
                // A manifest 404 is not "no such track", it is "no addon here".
                return .failure(AddonError.rejected("No manifest at that URL"))
            case .failure(let error):
                return .failure(error)
            }
        }
    }

    /// Whether `/search` answers, asked without reference to a manifest — the second opinion for
    /// an addon that never published one. Returns the row count; zero is a success.
    func probeSearch() async -> Result<Int, Error> {
        guard let url = endpoint(["search"], [("q", Self.probeQuery)]) else {
            return .failure(AddonError.rejected("That is not a usable address"))
        }
        return await fetch(url, as: AddonSearchResponse.self).map(\.tracks.count)
    }

    // MARK: Search and stream

    /// Tracks the addon holds for `query`. The protocol has no limit parameter; trimming is the
    /// caller's job.
    ///
    /// Optional `title` and `artist` ride along beside `q` (matching Android `AddonClient`) so addons
    /// can disambiguate multi-word titles across artists.
    func search(_ query: String, tier: String, title: String = "", artist: String = "") async -> Result<[AddonTrack], Error> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .success([]) }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let params = await settings(for: tier)
        var queryParams = params
        if !trimmedTitle.isEmpty { queryParams.append(("title", trimmedTitle)) }
        if !trimmedArtist.isEmpty { queryParams.append(("artist", trimmedArtist)) }
        queryParams.append(("q", trimmed))
        guard let url = endpoint(["search"], queryParams) else {
            return .failure(AddonError.rejected("That is not a usable address"))
        }
        let base = baseUrl
        // The parameters are in the key because they are in the request: the same query at a
        // different quality is a different question.
        return await searches.get(
            sharedCallKey(trimmed, trimmedTitle, trimmedArtist, Self.describe(params)),
            describe: { "▶ addon search(\(Self.redact(base))) q=\"\(trimmed)\" tier=\(tier)" }
        ) { [self] in
            await fetch(url, as: AddonSearchResponse.self)
        }.map(\.tracks)
    }

    /// A playable URL for one of this addon's own track ids. The id goes in as one path segment, so
    /// an id holding `/` or `?` can't rewrite the request into another endpoint.
    func stream(_ trackId: String, tier: String) async -> Result<AddonStream, Error> {
        let params = await settings(for: tier)
        guard let url = endpoint(["stream", trackId], params) else {
            return .failure(AddonError.rejected("That is not a usable address"))
        }
        let base = baseUrl
        return await streams.get(
            sharedCallKey(trackId, Self.describe(params)),
            describe: { "▶ addon stream(\(Self.redact(base))) id=\(trackId) tier=\(tier)" }
        ) { [self] in
            let request = await linkName(trackId, tier: tier)
            if let kept = await stillPlaying(request, trackId) { return .success(kept) }
            let answer = await fetch(url, as: AddonStream.self)
            if case .success(let found) = answer { keep(found, for: request) }
            return answer
        }
    }

    // MARK: Links found before

    /// The answer `/stream` gave before for this same request, if its link still sends audio. Asking
    /// again costs an add-on's daily limit; trying the link costs it nothing. A song found while the
    /// one before it played, then reached six minutes later, was asked for twice.
    private func stillPlaying(_ request: String, _ trackId: String) async -> AddonStream? {
        guard let kept = links.link(for: request) else { return nil }
        let minutes = Int(Date().timeIntervalSince(kept.at) / 60)
        var sends: Bool? = false
        if let link = URL(string: kept.stream.url) { sends = await sendsAudio(link) }
        guard let sends else {
            // Says nothing about the link: it is kept for when there is a connection.
            SourcesLog.d("the link found \(minutes) min ago for \(trackId) couldn't be tried just now; kept")
            return nil
        }
        if !sends, let spare = await playingSpare(of: kept.stream) {
            SourcesLog.d("the link found \(minutes) min ago for \(trackId) no longer plays, but \(URL(string: spare)?.host() ?? "a spare server") "
                + "still sends it; the addon isn't asked again")
            var stream = kept.stream
            stream.url = spare
            return stream
        }
        guard sends else {
            SourcesLog.d("the link found \(minutes) min ago for \(trackId) no longer plays; asking the addon for a new one")
            links.drop(request: request)
            return nil
        }
        SourcesLog.d("the link found \(minutes) min ago for \(trackId) still plays; the addon isn't asked again")
        return kept.stream
    }

    /// The first of the addon's other servers that still sends `stream`.
    private func playingSpare(of stream: AddonStream) async -> String? {
        for spare in stream.urls.filter({ $0 != stream.url }).prefix(AddonSource.mostSpares) {
            if let link = URL(string: spare), await sendsAudio(link) == true { return spare }
        }
        return nil
    }

    /// What a kept link is filed under: the add-on, the song and the quality asked for. Not the whole
    /// address, whose settings come from a manifest a resting add-on can't be asked for.
    private func linkName(_ trackId: String, tier: String) async -> String {
        let atmos = await atmosWanted()
        return sharedCallKey(baseUrl, trackId, tier, atmos ? "atmos" : "")
    }

    func hasKeptLink(for trackId: String, tier: String) async -> Bool {
        links.link(for: await linkName(trackId, tier: tier)) != nil
    }

    private func keep(_ stream: AddonStream, for request: String) {
        // A playlist's own links may have run out though the playlist still opens.
        guard stream.url.nonBlank != nil, stream.transport == nil else { return }
        links.keep(stream, lossless: AddonSource.format(of: stream, url: stream.url, tierName: "").isLossless == true, for: request)
    }

    /// Nil when nothing answered: the connection's doing, or a slow server's.
    private func sendsAudio(_ link: URL) async -> Bool? {
        guard link.scheme == "https" || link.scheme == "http" else { return false }
        var request = URLRequest(url: link)
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let probe = request
        guard let session = try? sourceID.flatMap({ try AddonProxyStore.shared.session(for: $0) }) ?? self.session else { return nil }
        let status: Int? = try? await withDeadline(Self.linkCheckTimeout) { () async throws -> Int? in
            // The headers are enough, and a server that ignores the range would send the whole file.
            let (bytes, response) = try await session.bytes(for: probe)
            bytes.task.cancel()
            return (response as? HTTPURLResponse)?.statusCode
        }
        return status.map { (200..<300).contains($0) }
    }

    // MARK: Settings passthrough

    /// The query parameters that travel with every request.
    ///
    /// The addon's declared defaults go on first, because that is what the reference host sends
    /// when the user changed nothing. Then `quality` is set to what is actually being asked for,
    /// negotiated against the addon's own option list when it enumerates one (an addon whose
    /// options are `high|normal|low` understands none of `LOSSLESS/HIGH/LOW`). The manifest is read
    /// best-effort: a briefly unreachable manifest costs a tier hint, not the search. Last comes the
    /// `atmos` hint.
    private func settings(for tier: String) async -> [(String, String)] {
        var params = await derivedSettings(for: tier)
        // Exactly `auto`: `1`/`true` select the spec's strict mode, where a track with no immersive
        // mix is an error rather than a stereo answer. Never an override: an addon that declared
        // its own `atmos` setting has said what it wants. Only sent when an Atmos answer would be
        // accepted (the device decodes it and the listener wants it). Asked on every call rather
        // than memoised with the rest, so a listener switching Atmos, or the audio route changing
        // to one that decodes it, is heard by the next request.
        if !params.contains(where: { $0.0 == Self.atmosKey }), await atmosWanted() {
            params.append((Self.atmosKey, Self.atmosAuto))
        }
        return params
    }

    /// What the manifest and the tier decide, without the `atmos` hint.
    private func derivedSettings(for tier: String) async -> [(String, String)] {
        // The derived parameters change only when the manifest does, and the manifest is fetched
        // once per TTL — so deriving them once per tier, briefly, is the same answer. A single
        // match asks several times (searches, streams, retries) and used to re-derive each time.
        if let memo = quietLock.withLock({ settingsMemo[tier] }),
           Date().timeIntervalSince(memo.at) < Self.settingsMemoLifetime {
            return memo.params
        }
        let declared = (try? await manifest().get())?.settings ?? []
        var params: [(String, String)] = []
        func set(_ key: String, _ value: String) {
            if let index = params.firstIndex(where: { $0.0 == key }) {
                params[index].1 = value
            } else {
                params.append((key, value))
            }
        }
        for setting in declared {
            guard let key = setting.key.nonBlank, let value = setting.defaultValue else { continue }
            set(key, value)
        }
        if tier.nonBlank != nil {
            let options = declared.first { $0.key == Self.qualityKey }?.optionChoices ?? []
            set(Self.qualityKey, Self.matchTier(tier, options: options) ?? tier)
        }
        quietLock.withLock { settingsMemo[tier] = (Date(), params) }
        return params
    }

    /// The option that best answers a request for `tier`, ranking Hi-Res Lossless above plain CD
    /// lossless regardless of option ordering; failing a match, falls back to high/first option.
    static func matchTier(_ tier: String, options: [String]) -> String? {
        matchTier(tier, options: options.map { AddonSetting.Option(value: $0) })
    }

    static func matchTier(_ tier: String, options: [AddonSetting.Option]) -> String? {
        guard !options.isEmpty else { return nil }
        let upperTier = tier.uppercased()
        if upperTier == tierLossless {
            return bestLosslessOption(in: options)
                ?? matchWords(highWords, in: options)
                ?? options.first?.value
        }
        if let exact = options.first(where: { $0.value.caseInsensitiveCompare(tier) == .orderedSame }) {
            return exact.value
        }
        let wanted = upperTier == tierLow ? lowWords : highWords
        return matchWords(wanted, in: options) ?? options.first?.value
    }

    private static func bestLosslessOption(in options: [AddonSetting.Option]) -> String? {
        var best: (score: Int, value: String)?
        for option in options {
            let score = losslessOptionScore(option)
            guard score > 0 else { continue }
            if best == nil || score > best!.score {
                best = (score, option.value)
            }
        }
        return best?.value
    }

    private static func losslessOptionScore(_ option: AddonSetting.Option) -> Int {
        let text = option.searchText.lowercased()
        let hiResScore = ModuleSource.hiResRank(text)
        if hiResScore > 0 { return hiResScore }
        if addonMaxWords.contains(where: { text.contains($0) }),
           !lossyOrLowHints.contains(where: { text.contains($0) }) {
            return 90
        }
        if option.value.caseInsensitiveCompare(tierLossless) == .orderedSame { return 20 }
        if losslessWords.contains(where: { text.contains($0) }) { return 10 }
        return 0
    }

    private static func matchWords(_ words: [String], in options: [AddonSetting.Option]) -> String? {
        options.first { option in
            let text = option.searchText.lowercased()
            return words.contains { text.contains($0) }
        }?.value
    }

    // MARK: Transport

    /// `{base}/{segments…}?{params}`, every part properly encoded.
    func endpoint(_ segments: [String], _ params: [(String, String)]) -> URL? {
        guard var components = URLComponents(string: baseUrl), let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https", components.host?.isEmpty == false else { return nil }
        var path = components.percentEncodedPath.trimmingTrailing("/")
        for segment in segments {
            path += "/" + (segment.addingPercentEncoding(withAllowedCharacters: Self.segmentAllowed) ?? segment)
        }
        components.percentEncodedPath = path
        var query = components.percentEncodedQuery.map { $0.isEmpty ? [] : [$0] } ?? []
        for (key, value) in params {
            query.append(Self.queryEncode(key) + "=" + Self.queryEncode(value))
        }
        components.percentEncodedQuery = query.isEmpty ? nil : query.joined(separator: "&")
        return components.url
    }

    private func fetch<T: Decodable>(_ url: URL, as type: T.Type) async -> Result<T, Error> {
        let started = ContinuousClock.now
        // The host and the endpoint (`/search`, `/stream/<id>`), never the token-bearing base path.
        let call = Self.redact(url.absoluteString) + endpoint(of: url)
        do {
            let data = try await body(url)
            let decoded = try JSONDecoder().decode(T.self, from: data)
            SourcesLog.d("  ✓ addon call \(call) answered in \(TrackLog.ms(since: started))ms")
            return .success(decoded)
        } catch {
            if !(error is CancellationError), (error as? AddonError) != .notFound {
                // A miss is not worth a line; everything else is — this is the only place that
                // knows why an addon didn't answer.
                SourcesLog.w("  ✗ addon call failed \(call) after \(TrackLog.ms(since: started))ms: \(error.localizedDescription)")
            }
            return .failure(error)
        }
    }

    /// The part of `url`'s path after this addon's base: the endpoint, without the token.
    private func endpoint(of url: URL) -> String {
        let full = url.absoluteString.before("?")
        return full.hasPrefix(baseUrl) ? String(full.dropFirst(baseUrl.count)) : ""
    }

    /// Until when this addon is left alone, or nil once that has passed: it said so itself (its last
    /// 429), or it stopped answering (``noteTrouble(_:)``).
    var restingUntil: Date? {
        let until = max(rests.until(restName) ?? .distantPast, quietLock.withLock { downUntil })
        return until > Date() ? until : nil
    }

    /// Lifts the rest the addon asked for, for the listener's own test.
    func askAnyway() {
        guard let until = rests.until(restName) else { return }
        SourcesLog.i("addon \(logName) is asked again though it said to wait until \(Self.clock(until)): Test was pressed")
        rests.rest(restName, until: nil)
    }

    /// Whether `error` means the server isn't working: it can't be reached, never answers, or
    /// answers with a server error. Not a refusal, a miss, a cancelled call, or the phone itself
    /// being without a connection, which says nothing about the addon.
    static func meansServerDown(_ error: Error) -> Bool {
        if case AddonError.unavailable = error { return true }
        guard let code = (error as? URLError)?.code else { return false }
        return [.timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .badServerResponse, .secureConnectionFailed].contains(code)
    }

    /// Counts a call that failed because the server isn't working. ``troublesBeforeRest`` in a row
    /// and the addon rests for ``restWhenDown``: every song was asking a dead server two or three
    /// times over, each until it timed out.
    private func noteTrouble(_ error: Error) {
        guard Self.meansServerDown(error) else { return }
        let until: Date? = quietLock.withLock {
            troubles += 1
            guard troubles >= Self.troublesBeforeRest else { return nil }
            troubles = 0
            downUntil = Date().addingTimeInterval(Self.restWhenDown)
            return downUntil
        }
        if let until {
            SourcesLog.w("addon \(Self.redact(baseUrl)) failed \(Self.troublesBeforeRest) calls in a row "
                + "(\(error.localizedDescription)); resting it until \(Self.clock(until)), so songs don't wait on it")
        }
    }

    /// Asks an addon that was resting for not answering again: the phone changed connection, or the
    /// listener is testing it. A rest the addon asked for itself (a 429) stands.
    func forgetTrouble() {
        let wasDown: Bool = quietLock.withLock {
            defer {
                troubles = 0
                downUntil = .distantPast
            }
            return downUntil > Date()
        }
        if wasDown { SourcesLog.d("addon \(Self.redact(baseUrl)) will be asked again: its rest for not answering is over") }
    }

    /// One GET, with the addon's own back-pressure honoured. A 429 is not waited out and asked
    /// again: a song is waiting, and asking again only keeps the limit going. The addon rests for
    /// as long as its `Retry-After` says (at least ``restAfterRateLimit``, at most
    /// ``restAfterRateLimitCap``); every call in that time fails at once, without a request, so the
    /// resolver moves on to the next source (a backup copy has its own client and its own rest).
    ///
    /// A wait of a few seconds that the addon states itself is waited out and the call made again
    /// (K007-K/BitChord): resting it for minutes would cost the next song its lossless copy too.
    private func body(_ url: URL, attempt: Int = 0) async throws -> Data {
        // Read again after each sleep: another call may have been told to wait longer meanwhile.
        while case let wait = quietLock.withLock({ briefWaitUntil }).timeIntervalSinceNow, wait > 0 {
            try await Task.sleep(for: .seconds(wait))
        }
        if let until = restingUntil {
            // Told apart, so a song nothing could play says the add-on's limit is why.
            if rests.until(restName).map({ $0 > Date() }) == true {
                SourcesLog.d("addon \(logName) isn't asked: it said too many requests, and rests until \(Self.clock(until))")
                throw AddonError.rateLimited
            }
            throw AddonError.unavailable("resting until \(Self.clock(until)) (not responding)")
        }

        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(BitChordHTTP.UserAgent.addon, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = Self.callTimeout
        if leased {
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        }
        // During initial discovery SourceFormats already received the editor's routed session.
        let session = try sourceID.flatMap { try AddonProxyStore.shared.session(for: $0) } ?? self.session
        if let sourceID { AddonUsage.shared.note(endpoint(of: url), source: sourceID) }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await withDeadline(Self.callTimeout) { [session, request] in
                try await AddonAddress.data(for: request, using: session)
            }
        } catch {
            noteTrouble(error)
            throw error
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        // Any answer but a server error is a working server.
        if status < 500 { quietLock.withLock { troubles = 0 } }
        noteCredits(response as? HTTPURLResponse, for: url)
        switch status {
        case 200..<300:
            guard let text = String(data: data, encoding: .utf8), text.nonBlank != nil else {
                throw AddonError.rejected("Empty response")
            }
            return data
        case 404:
            if let words = Self.words(in: data) { SourcesLog.d("addon \(logName) \(endpoint(of: url)): not held, it says: \(words)") }
            throw AddonError.notFound
        // A 5xx is a bad minute and will be tried again next track; a 4xx is the app asking for
        // something it will never be given. The Sources screen renders the two differently.
        case 500...:
            let failure = AddonError.unavailable("HTTP \(status)")
            noteTrouble(failure)
            throw failure
        case 429:
            let header = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")
            let stated = Self.stated(header)
            if let stated, stated > 0, stated <= Self.backoffCap, attempt < Self.briefWaits {
                let wait = max(stated, Self.backoffBase)
                quietLock.withLock { briefWaitUntil = max(briefWaitUntil, Date().addingTimeInterval(wait)) }
                SourcesLog.d("addon \(logName) \(endpoint(of: url)) said too many requests (Retry-After: \(header ?? "none")); "
                    + "asking it again after that, try \(attempt + 1) of \(Self.briefWaits)")
                return try await body(url, attempt: attempt + 1)
            }
            let rest = min(max(stated ?? 0, Self.restAfterRateLimit), Self.restAfterRateLimitCap)
            let until = Date().addingTimeInterval(rest)
            rests.rest(restName, until: until)
            SourcesLog.w("addon \(logName) \(endpoint(of: url)) said too many requests (Retry-After: \(header ?? "none")); "
                + "resting it until \(Self.clock(until)), so songs don't wait on it")
            throw AddonError.rateLimited
        default:
            let failure = Self.httpError(status: status, response: response as? HTTPURLResponse)
            if failure == .verificationRequired {
                quietLock.withLock { authRejected = true }
            } else if leased, [401, 403, 410].contains(status) {
                throw AddonRenewal.Refusal(reason: failure)
            }
            throw failure
        }
    }

    /// What the addon says is left of its daily limit, for the log (Muzo Data's docs name these
    /// headers), or once that it doesn't say.
    private func noteCredits(_ response: HTTPURLResponse?, for url: URL) {
        let path = endpoint(of: url)
        guard path.hasPrefix("/stream") || path.hasPrefix("/search"), let response else { return }
        guard let left = response.value(forHTTPHeaderField: "X-RateLimit-Remaining")?.nonBlank else {
            let first = quietLock.withLock { () -> Bool in
                defer { saidNoCredits = true }
                return !saidNoCredits
            }
            if first { SourcesLog.d("addon \(logName) doesn't say how many credits are left") }
            return
        }
        let stated = response.value(forHTTPHeaderField: "X-RateLimit-Limit")?.nonBlank
        credits.note(left: left, limit: stated, for: sourceID)
        let limit = stated.map { " of \($0)" } ?? ""
        let cost = response.value(forHTTPHeaderField: "X-RateLimit-Cost")?.nonBlank.map { "; this took \($0)" } ?? ""
        SourcesLog.d("addon \(logName) says \(left)\(limit) credits are left (HTTP \(response.statusCode)\(cost))")
    }

    /// The reason a server gives in an error answer, short enough for the log and with no address in it.
    static func words(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = ["error", "message", "detail"].compactMap({ object[$0] as? String }).first(where: { $0.nonBlank != nil })
        else { return nil }
        let line = text.split(whereSeparator: \.isWhitespace).filter { !$0.contains("://") }.joined(separator: " ")
        return line.isEmpty ? nil : String(line.prefix(140))
    }

    /// Seconds to wait after a 429, from the header when it sent one.
    /// What a `Retry-After` asks for, in seconds from `now`: it comes as a number or as a date.
    static func stated(_ header: String?, now: Date = Date()) -> TimeInterval? {
        guard let text = header?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if let seconds = Double(text) { return seconds.isFinite ? seconds : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text).map { $0.timeIntervalSince(now) }
    }

    static func retryAfter(_ header: String?, attempt: Int) -> TimeInterval {
        let stated = Self.stated(header)
        let backoff = backoffBase * Double(1 << attempt)
        return min(max(stated ?? backoff, backoffBase), backoffCap)
    }

    // MARK: Lifecycle

    /// Everything held about this addon, dropped: reached when the source is edited or removed.
    func clear() async {
        await manifests.clear()
        await searches.clear()
        await streams.clear()
        // Its rest and its links stand: they are the addon's, and the Test button's own client is
        // cleared a moment after it asked.
        quietLock.withLock {
            downUntil = .distantPast
            troubles = 0
            authRejected = false
            settingsMemo = [:]
        }
    }

    /// Clears any recorded HTTP 401 BitChord verification rejection so the next probe or lookup asks live.
    func clearAuthRejection() {
        quietLock.withLock { authRejected = false }
    }

    /// Makes the next catalogue and stream lookups real requests without disturbing one in flight —
    /// the listener's explicit "Upgrade quality", which must recover from a cached empty answer.
    func clearCompletedTrackCalls() async {
        clearAuthRejection()
        links.dropLesser()
        await searches.clearCompleted()
        await streams.clearCompleted()
    }

    // MARK: Constants and URL helpers

    static let bitChordAuthUnsupportedReason =
        "This addon requires app verification that BitChord for iOS can’t provide."

    /// Translates an unexpected non-2xx HTTP status into a specific ``AddonError``.
    static func httpError(status: Int, response: HTTPURLResponse?) -> AddonError {
        if status == 429 { return .rateLimited }
        if status == 401 {
            let challenge = response?.value(forHTTPHeaderField: "WWW-Authenticate")?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if challenge?.prefix(while: { !$0.isWhitespace && $0 != "," }) == "bitchord" {
                return .verificationRequired
            }
            return .rejected("HTTP 401 — Unauthorized")
        }
        if status >= 500 {
            return .unavailable("HTTP \(status)")
        }
        return .rejected("HTTP \(status)")
    }

    static let tierLossless = "LOSSLESS"
    static let tierHigh = "HIGH"
    static let tierLow = "LOW"

    private static let qualityKey = "quality"
    private static let atmosKey = "atmos"
    private static let atmosAuto = "auto"
    private static let addonMaxWords = ["master", "studio", "max", "ultra"]
    private static let lossyOrLowHints = ["mp3", "aac", "opus", "ogg", "320", "256", "128", "96", "64", "low", "normal", "standard"]
    private static let losslessWords = ["lossless", "flac", "alac", "hifi", "wav", "16-bit", "16bit", "best"]
    private static let highWords = ["high", "320", "normal", "standard"]
    private static let lowWords = ["low", "96", "128", "min"]

    /// How long a manifest is trusted. The spec's update story is "just update your server", so not
    /// for good; a few hours, because every read counts towards an addon's daily limit (16 of the
    /// 200 requests Muzo Data answered on 2026-12-24 before saying it had had enough).
    static let manifestTTL: TimeInterval = 6 * 3600
    /// Whether a catalogue holds a recording doesn't turn over hour to hour, and the second look asks
    /// the same question minutes after the first.
    static let searchTTL: TimeInterval = 60 * 60
    /// Short, because a stream URL's expiry is not ours to set; covers the two candidates one match
    /// tries in turn and the second look moments later.
    static let streamTTL: TimeInterval = 5 * 60
    /// Past ``streamTTL`` a link is tried before it is used again (``stillPlaying(_:_:)``), and the
    /// try is given this long.
    static let linkCheckTimeout: TimeInterval = 2
    /// How long an addon that answered 429 is left alone, unless its Retry-After asks for longer.
    static let restAfterRateLimit: TimeInterval = 3 * 60
    /// A daily limit says so in hours: asked every quarter of an hour, it held a song up over a
    /// second each time for the same answer.
    static let restAfterRateLimitCap: TimeInterval = 24 * 3600
    /// How many calls in a row have to fail on a server that isn't working before it is left alone,
    /// and for how long.
    static let troublesBeforeRest = 3
    static let restWhenDown: TimeInterval = 3 * 60
    private static let backoffBase: TimeInterval = 0.5
    /// The longest stated wait that is waited out; anything longer rests the addon.
    private static let backoffCap: TimeInterval = 8
    /// How many times one call waits like that before the addon is rested instead.
    private static let briefWaits = 2
    /// A ceiling on the whole call: a server dribbling a byte at a time never trips an idle timeout.
    /// The spec asks addons to answer search in under 5 s and streams in under 3.
    static let callTimeout: TimeInterval = 20
    /// An ordinary word: a probe that usually comes back full proves more than one that can't.
    private static let probeQuery = "music"

    /// A base URL from whatever was pasted. `https://host/` and `https://host/manifest.json` are
    /// both what people copy; any `.json` filename comes off (a manifest served as `addon.json`
    /// gives the same base), and a token-bearing path is otherwise left intact.
    static func normalizeBase(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingTrailing("/")
        let lastSegment = trimmed.afterLast("/", missing: "")
        if lastSegment.lowercased().hasSuffix(".json"), trimmed.contains("://") {
            return String(trimmed.dropLast(lastSegment.count)).trimmingTrailing("/")
        }
        return trimmed
    }

    static func manifestURL(_ base: String) -> URL {
        URL(string: base + "/manifest.json") ?? URL(string: "about:blank")!
    }

    /// An addon URL with its path hidden, for logging. The protocol puts a user's private token in
    /// the path, so the path is what a log line must not carry; the host is kept for traceability.
    static func redact(_ url: String) -> String {
        guard let parsed = URL(string: url), let scheme = parsed.scheme, let host = parsed.host(), !host.isEmpty else {
            return "***"
        }
        return "\(scheme)://\(host)/***"
    }

    private static func describe(_ params: [(String, String)]) -> String {
        params.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    /// RFC 3986 unreserved plus the sub-delims OkHttp leaves alone in a path segment; `/`, `?` and
    /// `#` are encoded.
    private static let segmentAllowed: CharacterSet = {
        var set = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        set.insert(charactersIn: "!$&'()*+,;=:@")
        return set
    }()

    private static let queryAllowed = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"
    )

    private static func queryEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? value
    }
}

/// Runs `operation`, failing with `URLError(.timedOut)` if it hasn't finished within `seconds`.
func withDeadline<T: Sendable>(_ seconds: TimeInterval, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw URLError(.timedOut)
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw URLError(.timedOut) }
        return first
    }
}

extension AddonClient {
    /// A time of day for log lines ("22:47"), in the phone's own time zone.
    static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
