import BitChordCore
import Foundation

/// A stream one client offered, and the identity its media fetch has to wear.
/// Port of `InnerTubeXResolver.Extracted`.
struct ExtractedStream: Sendable, Equatable {
    var videoId: String
    var url: URL
    var itag: Int
    var kbps: Int
    var mimeType: String
    var loudnessDb: Double?
    var contentLength: Int64?
    var approxDurationMs: Int64?
    var clientName: String
    var profileId: String
    var headers: [String: String]
    var expiresAt: Date?
    /// Reuse the probe performed during format selection or a race.
    var probeCheck: StreamURLProbe.Check?
    var usedAccount = false
    /// When the URL was made, to tell a refusal of an old visitor id's URL from a new one's.
    var mintedAt: Date?

    var resolved: ResolvedYouTubeStream {
        ResolvedYouTubeStream(
            videoId: videoId, url: url, itag: itag, kbps: kbps, mimeType: mimeType, loudnessDb: loudnessDb,
            contentLength: contentLength, approxDurationMs: approxDurationMs, clientName: clientName,
            profileId: profileId, mediaHeaders: headers, expiresAt: expiresAt
        )
    }
}

/// How a walk over the catalog ended.
enum ExtractionOutcome: Sendable, Equatable {
    case found(ExtractedStream)
    /// No client produced a usable stream.
    /// - permanent: a verdict about the track, when the answers support one.
    /// - offered: whether any client listed a format of the wanted container at all.
    case exhausted(permanent: PermanentReason?, offered: Bool, detail: Failure)

    struct Failure: Sendable, Equatable {
        let summary: String
        /// Only set when all requests failed in transport. An HTTP error is an answer.
        let connection: URLError.Code?
    }
}

/// Walks the client catalog for one videoId and returns the first usable stream. Port of
/// `InnerTubeXResolver` — the part of InnerTubeX this app used — with NewPipe's failsafe folded
/// in as the catalog's cipher tier.
///
/// Also the memory of what it minted: each URL's exact headers (so the media fetch is dressed
/// as the client that asked) and which client to bench when googlevideo refuses one mid-play.
actor InnerTubeStreamExtractor {
    private let session: URLSession
    private let catalog: [StreamClientProfile]
    private let visitorData: StreamVisitorDataStore
    private let cipher: StreamCipherSolver?
    private let poTokens: StreamPoTokenProvider?
    private let auth: StreamAuthProvider?
    private let language: @Sendable () -> String
    private let now: @Sendable () -> Date

    /// What each minted URL was, so its fetch can be dressed and its refusal attributed.
    private var minted: [URL: ExtractedStream] = [:]
    /// Clients refused a track mid-playback, by videoId, and until when.
    private var excluded: [String: [String: Date]] = [:]
    /// Clients whose URLs keep failing the probe across tracks, and until when. See `noteProbe`.
    private var benchedUntil: [String: Date] = [:]
    private var consecutiveProbeFailures: [String: Int] = [:]
    /// When each client's current run of refusals began, and when any client last served: a
    /// client refused while another plays is broken, all of them at once is YouTube's bad moment.
    private var refusedSince: [String: Date] = [:]
    private var lastServed: Date?
    /// See `takeFreshIdentity`.
    private var identityTriedAt: Date?
    private var identityChangedAt: Date?
    /// New visitor ids taken since YouTube last served a client that wears one.
    private var identityTries = 0
    /// The clients YouTube has served since launch, of those that wear the visitor id.
    private var servedClients: Set<String> = []
    private var identityRefresh: Task<Bool, Never>?
    /// Pause only the priority boost. The account remains available for tracks that need it.
    private var musicPriorityPausedUntil: Date = .distantPast
    private var musicMisses = 0
    /// Whether the account's own client served the last time it was asked, which is what earns it the
    /// first ask of a song.
    private var accountServes = false

    static let excludeDuration: TimeInterval = 10 * 60
    static let benchDuration: TimeInterval = 10 * 60
    /// The bench when no client is being served at all. Ten minutes of it left only the clients
    /// that never have the song, so every song failed long after YouTube had come round.
    static let everyoneRefusedBenchDuration: TimeInterval = 60
    /// How soon a refused URL may cost another new visitor id: a minute after the first, then twice
    /// as long each time nothing has been served since, up to the longest. A network googlevideo
    /// refuses whatever the id then costs a few, not one per song. It was ten minutes flat: on
    /// 2026-12-24 a new id was refused at once, the next was only allowed ten minutes later and was
    /// served at once, and two songs had been skipped in between.
    static let identityRefreshInterval: TimeInterval = 60
    static let longestIdentityRefreshInterval: TimeInterval = 10 * 60
    static func identityWait(afterTries tries: Int) -> TimeInterval {
        min(identityRefreshInterval * pow(2, Double(max(tries - 1, 0))), longestIdentityRefreshInterval)
    }
    /// Refusals in a row, across different tracks, before a client sits the walk out.
    static let benchAfterFailures = 3
    static let maxRemembered = 64
    static let requestTimeout: TimeInterval = 10

    init(
        session: URLSession, catalog: [StreamClientProfile], visitorData: StreamVisitorDataStore,
        cipher: StreamCipherSolver?, poTokens: StreamPoTokenProvider?, auth: StreamAuthProvider?,
        language: @escaping @Sendable () -> String, now: @escaping @Sendable () -> Date
    ) {
        self.session = session
        self.catalog = catalog
        self.visitorData = visitorData
        self.cipher = cipher
        self.poTokens = poTokens
        self.auth = auth
        self.language = language
        self.now = now
    }

    /// The first client in the catalog, not excluded or skipped, whose answer holds a usable
    /// format for `selection`.
    func extract(videoId: String, selection: StreamSelection, skip: Set<String>, preferAuthenticated: Bool = false,
                 probe: StreamURLProbe? = nil, signedInDenied: Bool = false) async -> ExtractionOutcome {
        var pending = Pending()
        return await extract(videoId: videoId, selection: selection, skip: skip, preferAuthenticated: preferAuthenticated,
                             probe: probe, signedInDenied: signedInDenied, pending: &pending)
    }

    /// Keep the other answer across probe failures, scoped to one playback or download walk.
    struct Pending: Sendable {
        fileprivate var answers: [String: Attempt] = [:]
    }

    func extract(videoId: String, selection: StreamSelection, skip: Set<String>, preferAuthenticated: Bool,
                 probe: StreamURLProbe?, signedInDenied: Bool, pending: inout Pending) async -> ExtractionOutcome {
        // A new visitor id is on its way because a link was just refused: the old one would only be
        // refused again.
        if let identityRefresh { _ = await identityRefresh.value }
        let authSession = await auth?.streamAuthSession()
        let ruledOut = excludedClients(for: videoId).union(skip)
        var permanent: [PermanentReason] = []
        var accountAgeGate = false
        var signedInPlayable = false
        var prioritizedSession = false
        var answers = 0
        var offered = false
        var refreshedVisitorData = false
        var timeouts = 0
        var networkFailures: [URLError.Code] = []
        var details: [String] = []

        var queue = catalog.filter { !ruledOut.contains($0.id) && !isBenched($0.id) }
        if queue.isEmpty {
            // Everything benched: better to ask a benched client than nobody.
            queue = catalog.filter { !ruledOut.contains($0.id) }
        }
        if preferAuthenticated, authSession != nil {
            queue = queue.filter { $0.sendsAuth } + queue.filter { !$0.sendsAuth }
        } else if authSession != nil, accountServes, skip.isEmpty, now() >= musicPriorityPausedUntil,
                  let music = queue.firstIndex(where: { $0.id == StreamClientProfile.webRemix.id && $0.sendsAuth }) {
            // Android gives the active Music account the first chance even without Premium. Here only
            // while that works: in the owner's log it was refused 90 times out of 93, and every
            // refusal held the song up half a second before the client that did serve was asked. It
            // is still asked after the others, and at once for an age-restricted song.
            // Moving only an eligible entry preserves the cooldown and per-track exclusions.
            let profile = queue.remove(at: music)
            queue.insert(profile, at: 0)
        }
        // Race only the first lookup. Premium requests keep their account/quality priority.
        if skip.isEmpty, !preferAuthenticated, let probe, let first = queue.first,
           !first.usesPlayerScript || cipher != nil {
            let fallbackID = first.id == StreamClientProfile.visionOS.id
                ? StreamClientProfile.androidVR.id : StreamClientProfile.visionOS.id
            if let backup = queue.first(where: { $0.id == fallbackID && !$0.sendsAuth && !$0.usesPlayerScript }) {
                pending.answers = await race(first, backup, videoId: videoId, selection: selection, auth: authSession, probe: probe)
                if !Task.isCancelled, let winner = pending.answers.values.compactMap(\.stream).first(where: { $0.probeCheck?.verdict == .ok }) {
                    if winner.profileId == backup.id, first.id == StreamClientProfile.webRemix.id,
                       authSession != nil, let miss = pending.answers[first.id], miss.stream?.probeCheck?.verdict != .unreachable {
                        noteMusicMiss()
                    }
                    remember(winner)
                    return .found(winner)
                }
            }
        }
        var index = 0
        while index < queue.count {
            if Task.isCancelled { break }
            let profile = queue[index]
            if profile.usesPlayerScript && cipher == nil {
                index += 1
                continue
            }
            let attempt: Attempt
            if let prior = pending.answers.removeValue(forKey: profile.id) {
                attempt = prior
            } else {
                attempt = await ask(profile, videoId: videoId, selection: selection, auth: authSession, probe: probe)
            }
            if Task.isCancelled { break }
            let response: PlayerResponse
            do {
                response = try attempt.response.get()
            } catch {
                let message: String
                if let failure = error as? URLError {
                    switch failure.code {
                    case .timedOut, .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff,
                         .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
                        networkFailures.append(failure.code)
                    default: break
                    }
                    message = StreamResolutionError.connectionFailed(failure.code).localizedDescription
                } else if case StreamResolutionError.noPlayableStream(let detail) = error {
                    message = detail
                } else {
                    message = (error as? StreamResolutionError)?.localizedDescription ?? "invalid player response"
                }
                details.append("\(profile.id): \(message)")
                streamLog.warning("\(profile.id, privacy: .public) player request failed for \(videoId, privacy: .public): \(message, privacy: .public)")
                // No network, or one that stopped answering: every other client would fail the
                // same way, each after a request timeout of its own. One timeout alone may
                // be one slow host, so it takes a second in a row, from the next client, to end
                // the walk: a client that answers in between shows the network is up.
                if Self.isOffline(error) { break }
                if !Task.isCancelled, authSession != nil, profile.id == StreamClientProfile.webRemix.id {
                    noteMusicMiss()
                }
                timeouts = (error as? URLError)?.code == .timedOut ? timeouts + 1 : 0
                if timeouts >= 2 { break }
                index += 1
                continue
            }
            answers += 1
            timeouts = 0
            let verdict = PlayabilityVerdict.classify(response.playabilityStatus)
            switch verdict {
            case .botCheck:
                details.append("\(profile.id): bot check")
                if !refreshedVisitorData {
                    // Once per walk: an id can be burned while the session around it is fine.
                    refreshedVisitorData = true
                    _ = await visitorData.visitorData(refresh: true)
                    continue
                }
            case .refused(let why):
                details.append("\(profile.id): \(why)")
            case .permanent(let reason):
                details.append("\(profile.id): \(reason)")
                permanent.append(reason)
                if reason == .ageRestricted, profile.sendsAuth, authSession != nil { accountAgeGate = true }
                // An anonymous age prompt is a reason to ask the active account immediately.
                // Include temporarily benched account clients, respecting this track's exclusions.
                if reason == .ageRestricted, authSession != nil, !profile.sendsAuth, !prioritizedSession {
                    prioritizedSession = true
                    let tried = Set(queue.prefix(index + 1).map(\.id))
                    let remaining = catalog.filter { $0.sendsAuth && !tried.contains($0.id) && !ruledOut.contains($0.id) }
                    queue = Array(queue.prefix(index + 1)) + remaining + queue.dropFirst(index + 1).filter { !$0.sendsAuth }
                }
            case .playable:
                if authSession != nil, profile.sendsAuth { signedInPlayable = true }
                if selection.offersContainer(response.audioFormats) { offered = true }
                if let stream = attempt.stream {
                    remember(stream)
                    return .found(stream)
                }
                details.append("\(profile.id): no usable format")
            }
            if !Task.isCancelled, authSession != nil, profile.id == StreamClientProfile.webRemix.id {
                noteMusicMiss()
            }
            index += 1
        }
        var reason = Self.verdict(permanent, answers: answers)
        // An anonymous age prompt alone says nothing about a signed-in listener. A previous
        // round may already have tried the account's media and received an explicit denial.
        if reason == .ageRestricted, authSession != nil, (!(accountAgeGate || signedInDenied) || signedInPlayable),
           catalog.contains(where: { $0.sendsAuth }) {
            reason = nil
        }
        return .exhausted(
            permanent: reason, offered: offered,
            detail: .init(
                summary: details.isEmpty ? "no client to ask" : details.joined(separator: "; "),
                connection: answers == 0 && networkFailures.count == details.count ? networkFailures.last : nil
            )
        )
    }

    fileprivate struct Attempt: Sendable {
        let response: Result<PlayerResponse, Error>
        var stream: ExtractedStream?
    }

    /// A fast answer (including a failure) resumes the normal walk immediately. Once both
    /// requests are running, a failure must never cancel a potentially playable answer.
    private func race(_ first: StreamClientProfile, _ backup: StreamClientProfile, videoId: String,
                      selection: StreamSelection, auth: StreamAuthSession?, probe: StreamURLProbe) async -> [String: Attempt] {
        await withTaskGroup(of: (String, Attempt)?.self) { group in
            group.addTask {
                (first.id, await self.ask(first, videoId: videoId, selection: selection, auth: auth, probe: probe, racing: true))
            }
            group.addTask {
                // A nil result is the deadline. On early completion the loop has already exited.
                try? await Task.sleep(for: .milliseconds(1500))
                return nil
            }
            var answers: [String: Attempt] = [:]
            var startedBackup = false
            for await result in group {
                if Task.isCancelled { break }
                guard let (id, answer) = result else {
                    startedBackup = true
                    TrackLog.d("Streams", "Still waiting for \(first.id) after 1.5s, also asking \(backup.id)", about: videoId)
                    group.addTask {
                        (backup.id, await self.ask(backup, videoId: videoId, selection: selection, auth: nil, probe: probe, racing: true))
                    }
                    continue
                }
                answers[id] = answer
                if !startedBackup || answer.stream?.probeCheck?.verdict == .ok { break }
            }
            group.cancelAll()
            return answers
        }
    }

    private func ask(_ profile: StreamClientProfile, videoId: String, selection: StreamSelection,
                     auth: StreamAuthSession?, probe: StreamURLProbe?, racing: Bool = false) async -> Attempt {
        do {
            try Task.checkCancellation()
            let response = try await requestPlayer(profile, videoId: videoId, auth: auth)
            var answer = Attempt(response: .success(response))
            if PlayabilityVerdict.classify(response.playabilityStatus) == .playable {
                answer.stream = await candidate(response, profile: profile, videoId: videoId, selection: selection,
                                                usedAccount: profile.sendsAuth && auth != nil, probe: probe, racing: racing)
            }
            return answer
        } catch {
            if !Task.isCancelled, let failure = error as? URLError {
                TrackLog.w("Streams", "/player client=\(profile.id) transport=\(failure.code.rawValue)", about: videoId)
            }
            return Attempt(response: .failure(error))
        }
    }

    private func candidate(_ response: PlayerResponse, profile: StreamClientProfile, videoId: String,
                           selection: StreamSelection, usedAccount: Bool, probe: StreamURLProbe?, racing: Bool) async -> ExtractedStream? {
        let formats = response.audioFormats
        guard let preferred = selection.pick(from: formats) else {
            return nil
        }
        // A playable response can offer both Opus and AAC, including on the direct
        // path. Keep the same recording, codec policy and download container.
        var candidates = [preferred]
        if probe != nil {
            let others = formats.filter { $0.itag != preferred.itag && $0.kbps <= selection.maxKbps }
            if let alternate = selection.pick(from: others.filter { $0.isMP4Audio }) ?? selection.pick(from: others) {
                candidates.append(alternate)
            }
        }
        var refused: ExtractedStream?
        for format in candidates {
            if Task.isCancelled { break }
            do {
                var stream = try await makeStream(format, response: response, profile: profile, videoId: videoId)
                stream.usedAccount = usedAccount
                if let probe, racing || (candidates.count > 1 && format.itag == preferred.itag) {
                    stream.probeCheck = await probe.check(stream.url, headers: stream.headers, videoId: videoId)
                    if stream.probeCheck?.verdict == .refused, candidates.count > 1, format.itag == preferred.itag {
                        TrackLog.d("Streams", "Preferred audio format refused, trying alternate encoding", about: videoId)
                        refused = stream
                        continue
                    }
                }
                return stream
            } catch {
                if Task.isCancelled { return nil }
                streamLog.warning("\(profile.id, privacy: .public) format for \(videoId, privacy: .public) unusable: \(error.localizedDescription, privacy: .public)")
            }
        }
        return refused
    }

    /// The device has no network at all. Fast, possibly host-specific failures (a refused
    /// connection, an unknown host) and a dropped connection (a Wi-Fi to cellular switch, after
    /// which the next request may well go through) still let the walk try the next client.
    static func isOffline(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].contains(error.code)
    }

    /// A permanent verdict needs support. An age gate or region block from any client that
    /// answered stands (the ones that did not say so said something vaguer, like WEB_REMIX's
    /// "Video unavailable" for anything that is not music). "Removed" needs every answer to agree.
    static func verdict(_ reasons: [PermanentReason], answers: Int) -> PermanentReason? {
        let specific = reasons.filter { $0 != .removed }
        if let strongest = specific.min() { return strongest }
        if !reasons.isEmpty, reasons.count == answers { return .removed }
        return nil
    }

    // MARK: - Minted URLs

    /// Headers the media fetch for `url` must carry, when this extractor minted it.
    func headers(for url: URL) -> [String: String]? { minted[url]?.headers }

    /// Records that googlevideo refused `url` mid-playback.
    /// - Returns: the videoId it was minted for, or nil when this extractor did not mint it.
    func onRefused(_ url: URL) async -> String? {
        guard let refused = minted.removeValue(forKey: url) else { return nil }
        exclude(videoId: refused.videoId, profileId: refused.profileId)
        TrackLog.w(StreamResolver.logCategory, "YouTube: \(refused.profileId)'s link was refused while playing (made for "
            + "\(StreamURLProbe.addressType(madeFor: refused.url)))", about: refused.videoId)
        // The refusal may be the visitor id's. With a new one the client gets this track back.
        if await takeFreshIdentity(after: refused) {
            excluded[refused.videoId]?[refused.profileId] = nil
        }
        // A refused deciphered URL is the signal the cipher config may be stale; it has its own cooldown.
        if let profile = catalog.first(where: { $0.id == refused.profileId }), profile.usesPlayerScript {
            await cipher?.refreshAfterStreamRejection()
        }
        return refused.videoId
    }

    func exclude(videoId: String, profileId: String) {
        streamLog.warning("\(profileId, privacy: .public) refused \(videoId, privacy: .public); skipping it for this track")
        if excluded.count >= Self.maxRemembered, excluded[videoId] == nil {
            let current = now()
            excluded = excluded.filter { entry in entry.value.values.contains { $0 > current } }
            // Still full of live entries: the one that lapses soonest goes, the rest keep their word.
            if excluded.count >= Self.maxRemembered,
               let oldest = excluded.min(by: { ($0.value.values.max() ?? .distantPast) < ($1.value.values.max() ?? .distantPast) })?.key {
                excluded[oldest] = nil
            }
        }
        excluded[videoId, default: [:]][profileId] = now().addingTimeInterval(Self.excludeDuration)
    }

    /// googlevideo refused a URL this extractor made: take a new visitor id, so the same client can
    /// be asked once more. How soon again: ``identityWait(afterTries:)``.
    ///
    /// Idea and measurement from tcvrf1266-cell/BitChord (7ea7b26e), 2026-12-17: with the saved id
    /// every client was refused, on home Wi-Fi and on mobile; with a new id the same request from
    /// the same connection was served whole. Learn000/BitChord (4b069881) does the same after a
    /// whole failed walk. Different here: a URL made with the account's own visitor id or the
    /// embed page's is not worth a new one, since those clients never wear the saved id.
    /// - Returns: whether a different id is in hand than the one `refused` was made with.
    func takeFreshIdentity(after refused: ExtractedStream) async -> Bool {
        guard !refused.usedAccount,
              catalog.first(where: { $0.id == refused.profileId })?.embedsPage != true else { return false }
        // A client that has never been served here is refused whatever the id, so its refusal is no
        // reason to give up one that works. On 2026-12-24 at 19:22 a song the working client doesn't
        // have went to tv_simply, which is always refused: an id served four minutes earlier was
        // replaced, the new one was refused everywhere, and nothing played.
        if !servedClients.isEmpty, !servedClients.contains(refused.profileId) {
            TrackLog.d(StreamResolver.logCategory, "YouTube: \(refused.profileId)'s link refused, but it has never been served here; "
                + "keeping the visitor id, which works for \(servedClients.sorted().joined(separator: ", "))", about: refused.videoId)
            return false
        }
        if let identityRefresh { return await identityRefresh.value }
        // Another song already brought a new id after this URL was made.
        if let changed = identityChangedAt, let minted = refused.mintedAt, changed > minted { return true }
        let current = now()
        if let last = identityTriedAt, current.timeIntervalSince(last) < Self.identityWait(afterTries: identityTries) { return false }
        identityTriedAt = current
        identityTries += 1
        let videoId = refused.videoId
        let task = Task { await self.replaceIdentity(videoId: videoId) }
        identityRefresh = task
        let replaced = await task.value
        identityRefresh = nil
        return replaced
    }

    private func replaceIdentity(videoId: String) async -> Bool {
        let started = Date()
        let before = await visitorData.current
        let described = await visitorData.summary
        let after = await visitorData.visitorData(refresh: true)
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        guard let after, after != before else {
            TrackLog.w(StreamResolver.logCategory, "YouTube: link refused, but no new visitor id could be had in \(ms)ms "
                + "(kept: \(described))", about: videoId)
            return false
        }
        identityChangedAt = now()
        // Refusals judged the old id.
        clearBenches()
        excluded.removeAll()
        TrackLog.w(StreamResolver.logCategory, "YouTube: link refused; new visitor id in \(ms)ms (old one: \(described)); "
                + "if this one is refused too, another in \(Int(Self.identityWait(afterTries: identityTries) / 60)) min",
                   about: videoId)
        return true
    }

    private func clearBenches() {
        benchedUntil.removeAll()
        consecutiveProbeFailures.removeAll()
        refusedSince.removeAll()
    }

    /// The phone moved between Wi-Fi and mobile: refusals on the old connection say nothing here.
    /// - Returns: how many clients were being rested or kept off a track.
    func connectionChanged() -> Int {
        let current = now()
        let rested = benchedUntil.values.filter { $0 > current }.count
        let kept = excluded.values.reduce(0) { $0 + $1.values.filter { $0 > current }.count }
        clearBenches()
        excluded.removeAll()
        return rested + kept
    }

    /// A new cookie or visitor means a new hearing for every client.
    func onSessionChanged() {
        excluded.removeAll()
        minted.removeAll()
        clearBenches()
        musicMisses = 0
        musicPriorityPausedUntil = .distantPast
        accountServes = false
    }

    private func noteMusicMiss() {
        accountServes = false
        musicMisses += 1
        if musicMisses >= Self.benchAfterFailures {
            musicPriorityPausedUntil = now().addingTimeInterval(30 * 60)
            musicMisses = 0
        }
    }

    /// Feeds the probe's verdict back. A client whose URLs are refused on three different tracks
    /// in a row sits the walk out for ten minutes, so a whole-catalog regression (ANDROID_VR's
    /// one-minute URLs, today) costs three tracks a wasted request each rather than every track.
    /// One success clears the count. When no other client has served anything since the refusals
    /// began, nobody is being served, and everyone rests one minute instead of ten.
    func noteProbe(profileId: String, ok: Bool) {
        if profileId == StreamClientProfile.webRemix.id {
            if ok {
                musicMisses = 0
                musicPriorityPausedUntil = .distantPast
                accountServes = true
            } else {
                noteMusicMiss()
            }
        }
        if ok {
            consecutiveProbeFailures[profileId] = nil
            benchedUntil[profileId] = nil
            refusedSince[profileId] = nil
            lastServed = now()
            // The account's client wears the account's id: it serving says nothing of the other.
            if profileId != StreamClientProfile.webRemix.id {
                identityTries = 0
                servedClients.insert(profileId)
            }
            return
        }
        let since = refusedSince[profileId] ?? now()
        refusedSince[profileId] = since
        let failures = (consecutiveProbeFailures[profileId] ?? 0) + 1
        if consecutiveProbeFailures.count >= Self.maxRemembered { consecutiveProbeFailures.removeAll() }
        consecutiveProbeFailures[profileId] = failures
        if failures >= Self.benchAfterFailures {
            let othersServe = lastServed.map { $0 > since } ?? false
            let rest = othersServe ? Self.benchDuration : Self.everyoneRefusedBenchDuration
            TrackLog.w(StreamResolver.logCategory, "YouTube: resting \(profileId) for \(Int(rest / 60)) min after \(failures) "
                + "refusals in a row (\(othersServe ? "others still work" : "every way is being refused"))")
            if benchedUntil.count >= Self.maxRemembered {
                let current = now()
                benchedUntil = benchedUntil.filter { $0.value > current }
                if benchedUntil.count >= Self.maxRemembered { benchedUntil.removeAll() }
            }
            let until = now().addingTimeInterval(rest)
            if !othersServe { benchedUntil = benchedUntil.mapValues { min($0, until) } }
            benchedUntil[profileId] = until
            consecutiveProbeFailures[profileId] = 0
            refusedSince[profileId] = nil
        }
    }

    func isBenched(_ profileId: String) -> Bool {
        guard let until = benchedUntil[profileId] else { return false }
        if now() < until { return true }
        benchedUntil[profileId] = nil
        return false
    }

    private func excludedClients(for videoId: String) -> Set<String> {
        guard var entries = excluded[videoId] else { return [] }
        let current = now()
        entries = entries.filter { $0.value > current }
        excluded[videoId] = entries.isEmpty ? nil : entries
        return Set(entries.keys)
    }

    private func remember(_ stream: ExtractedStream) {
        if minted.count >= Self.maxRemembered { minted.removeAll() }
        minted[stream.url] = stream
    }

    // MARK: - Requests

    private func requestPlayer(
        _ profile: StreamClientProfile, videoId: String, auth: StreamAuthSession?
    ) async throws -> PlayerResponse {
        let sessionAuth = profile.sendsAuth ? auth : nil
        var embed: EmbedConfig?
        if profile.embedsPage {
            embed = try await embedConfig(videoId: videoId, profile: profile)
        }
        var visitor = embed?.visitorData ?? sessionAuth?.visitorData
        if visitor == nil { visitor = await visitorData.visitorData() }
        if profile.requiresVisitorData && visitor == nil {
            throw StreamResolutionError.noPlayableStream(detail: "no visitor id for \(profile.clientName)")
        }
        var signatureTimestamp: Int?
        if profile.usesPlayerScript {
            signatureTimestamp = await cipher?.signatureTimestamp()
            guard signatureTimestamp != nil else {
                throw StreamResolutionError.noPlayableStream(detail: "no signature timestamp for \(profile.clientName)")
            }
        }
        var clientVersion = embed?.clientVersion ?? profile.clientVersion
        if profile.clientName == "WEB_REMIX" {
            if let live = sessionAuth?.webRemixClientVersion {
                clientVersion = live
            } else if let live = await visitorData.shellClientVersion {
                clientVersion = live
            }
        }
        let poToken = await poTokenIfUseful(for: profile, videoId: videoId, visitorData: visitor)
        let request = try Self.playerRequest(
            profile: profile, clientVersion: clientVersion, videoId: videoId, visitorData: visitor,
            signatureTimestamp: signatureTimestamp, auth: sessionAuth, poToken: poToken,
            language: language(), cpn: Self.newCpn(), now: now(), embed: embed
        )
        let (data, response) = try await session.musicSession().data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            TrackLog.w("Playability", "/player client=\(profile.id) HTTP=\(status)\(Self.errorMessage(in: data))", about: videoId)
            throw StreamResolutionError.noPlayableStream(detail: "\(profile.clientName) player HTTP \(status)")
        }
        var decoded = try PlayerResponse.decode(data)
        if !Task.isCancelled, decoded.playabilityStatus?.status != "OK" {
            let state = decoded.playabilityStatus?.status ?? "missing"
            let reason = (decoded.playabilityStatus?.explanation ?? "")
                .replacingOccurrences(of: #"(?i)https?://\S+"#, with: "[link]", options: .regularExpression)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(240)
            TrackLog.w("Playability", "/player client=\(profile.id) status=\(state) reason=\(reason.isEmpty ? "unspecified" : String(reason))", about: videoId)
        }
        if let poToken { decoded.attachedPoToken = poToken }
        return decoded
    }

    /// YouTube's own words for a refused `player` request, short enough for the log.
    static func errorMessage(in data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = (object["error"] as? [String: Any])?["message"] as? String, !message.isEmpty else { return "" }
        let words = message.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return " (\(words.prefix(120)))"
    }

    /// What the embedded player's `player` request borrows from its embed page's ytcfg (yt-dlp's
    /// `web_embedded`: `_download_ytcfg` + `_fix_embedded_ytcfg` + `encryptedHostFlags`).
    struct EmbedConfig {
        /// Any non-YouTube page: what the request claims to be embedded on.
        static let embedUrl = "https://www.reddit.com/"
        var client: [String: Any]
        var thirdParty: [String: Any]
        var clientVersion: String?
        var visitorData: String?
        var encryptedHostFlags: String?
    }

    private func embedConfig(videoId: String, profile: StreamClientProfile) async throws -> EmbedConfig {
        var components = URLComponents(string: "https://www.youtube.com/embed/\(videoId)")!
        components.queryItems = [URLQueryItem(name: "html5", value: "1")]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = Self.requestTimeout
        request.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(EmbedConfig.embedUrl, forHTTPHeaderField: "Referer")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("en-us,en;q=0.5", forHTTPHeaderField: "Accept-Language")
        let (data, response) = try await session.musicSession().data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let html = String(data: data, encoding: .utf8) else {
            throw StreamResolutionError.noPlayableStream(detail: "embed page HTTP \(status)")
        }
        guard let config = Self.parseEmbedConfig(html) else {
            throw StreamResolutionError.noPlayableStream(detail: "no ytcfg on the embed page")
        }
        return config
    }

    /// Reads every `ytcfg.set({...})` on the page, merged, into an ``EmbedConfig``.
    static func parseEmbedConfig(_ html: String) -> EmbedConfig? {
        var merged: [String: Any] = [:]
        var searchStart = html.startIndex
        while let marker = html.range(of: "ytcfg.set({", range: searchStart..<html.endIndex) {
            let open = html.index(before: marker.upperBound)
            guard let close = matchingBrace(in: html, from: open) else { break }
            let json = String(html[open...close])
            if let data = json.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                merged.merge(object) { _, new in new }
            }
            searchStart = html.index(after: close)
        }
        guard let context = merged["INNERTUBE_CONTEXT"] as? [String: Any],
              let client = context["client"] as? [String: Any] else { return nil }
        let flags = ((merged["WEB_PLAYER_CONTEXT_CONFIGS"] as? [String: Any])?["WEB_PLAYER_CONTEXT_CONFIG_ID_EMBEDDED_PLAYER"]
            as? [String: Any])?["encryptedHostFlags"] as? String
        return EmbedConfig(
            client: client,
            thirdParty: context["thirdParty"] as? [String: Any] ?? [:],
            clientVersion: client["clientVersion"] as? String ?? merged["INNERTUBE_CLIENT_VERSION"] as? String,
            visitorData: client["visitorData"] as? String ?? merged["VISITOR_DATA"] as? String,
            encryptedHostFlags: flags
        )
    }

    /// The `}` closing the `{` at `open`, skipping braces inside JSON strings.
    private static func matchingBrace(in text: String, from open: String.Index) -> String.Index? {
        var depth = 0
        var inString = false
        var escaped = false
        var index = open
        while index < text.endIndex {
            let character = text[index]
            if inString {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
            } else if character == "\"" {
                inString = true
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 { return index }
            }
            index = text.index(after: index)
        }
        return nil
    }

    private func poTokenIfUseful(
        for profile: StreamClientProfile, videoId: String, visitorData: String?
    ) async -> StreamPoToken? {
        guard profile.usesPoToken, let poTokens, let visitorData else { return nil }
        do {
            return try await poTokens.poToken(videoId: videoId, visitorData: visitorData)
        } catch {
            // Walking on without a token beats blocking the whole play path on one.
            streamLog.warning("no PoToken for \(profile.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            TrackLog.w(StreamResolver.logCategory, "YouTube: no PoToken for \(profile.id): \(error.localizedDescription)", about: videoId)
            return nil
        }
    }

    /// The `player` request exactly as this client would send it.
    static func playerRequest(
        profile: StreamClientProfile, clientVersion: String, videoId: String, visitorData: String?,
        signatureTimestamp: Int?, auth: StreamAuthSession?, poToken: StreamPoToken?, language: String,
        cpn: String, now: Date, embed: EmbedConfig? = nil
    ) throws -> URLRequest {
        var client: [String: Any] = [
            "clientName": profile.clientName,
            "clientVersion": clientVersion,
            "hl": language,
            "gl": "US",
            "utcOffsetMinutes": 0,
        ]
        if let value = profile.clientScreen { client["clientScreen"] = value }
        if let value = profile.platform { client["platform"] = value }
        if let value = profile.deviceMake { client["deviceMake"] = value }
        if let value = profile.deviceModel { client["deviceModel"] = value }
        if let value = profile.osName { client["osName"] = value }
        if let value = profile.osVersion { client["osVersion"] = value }
        if let value = profile.androidSdkVersion { client["androidSdkVersion"] = value }
        if profile.origin == nil { client["userAgent"] = profile.userAgent }
        if let visitorData { client["visitorData"] = visitorData }

        var user: [String: Any] = ["lockedSafetyMode": false]
        if let dataSyncId = auth?.dataSyncId, !dataSyncId.isEmpty { user["onBehalfOfUser"] = dataSyncId }

        var context: [String: Any] = [
            "client": client,
            "request": ["internalExperimentFlags": [Any](), "useSsl": true] as [String: Any],
            "user": user,
        ]
        if let embed {
            // The embed page's own client block (visitor id, version, form factor) with this
            // request's language, and a third-party embed URL: the embedded player refuses a
            // request that claims to be embedded on YouTube itself.
            var embedClient = embed.client
            embedClient["hl"] = language
            embedClient["clientName"] = profile.clientName
            embedClient["clientVersion"] = clientVersion
            if let visitorData { embedClient["visitorData"] = visitorData }
            context["client"] = embedClient
            var thirdParty = embed.thirdParty
            thirdParty["embedUrl"] = EmbedConfig.embedUrl
            context["thirdParty"] = thirdParty
        }
        var body: [String: Any] = [
            "context": context,
            "videoId": videoId,
            "cpn": cpn,
            "contentCheckOk": true,
            "racyCheckOk": true,
        ]
        if let signatureTimestamp {
            var playback: [String: Any] = [
                "html5Preference": "HTML5_PREF_WANTS",
                "signatureTimestamp": signatureTimestamp,
            ]
            if let origin = profile.origin { playback["referer"] = "\(origin)/watch?v=\(videoId)" }
            if let flags = embed?.encryptedHostFlags { playback["encryptedHostFlags"] = flags }
            body["playbackContext"] = ["contentPlaybackContext": playback]
        }
        if let poToken { body["serviceIntegrityDimensions"] = ["poToken": poToken.playerRequestToken] }

        var components = URLComponents()
        components.scheme = "https"
        components.host = profile.endpointHost
        components.path = "/youtubei/v1/player"
        var query = [URLQueryItem(name: "prettyPrint", value: "false")]
        if profile.endpointHost.hasSuffix("googleapis.com") {
            // NewPipe's shape for this host: a random `t` and the id again.
            query.append(URLQueryItem(name: "t", value: randomToken(length: 12)))
            query.append(URLQueryItem(name: "id", value: videoId))
        }
        components.queryItems = query

        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.timeoutInterval = requestTimeout
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(profile.clientNameId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        if let visitorData { request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        if let origin = profile.origin {
            request.setValue(origin, forHTTPHeaderField: "Origin")
            request.setValue("\(origin)/", forHTTPHeaderField: "Referer")
        }
        for (name, value) in profile.extraHeaders { request.setValue(value, forHTTPHeaderField: name) }
        if let auth {
            let origin = profile.origin ?? StreamPlayerClient.youtubeOrigin
            request.setValue(origin, forHTTPHeaderField: "X-Origin")
            for (name, value) in auth.headers(origin: origin, now: now) { request.setValue(value, forHTTPHeaderField: name) }
        }
        return request
    }

    // MARK: - Formats

    private func makeStream(
        _ format: PlayerResponse.Format, response: PlayerResponse, profile: StreamClientProfile, videoId: String
    ) async throws -> ExtractedStream {
        var url: URL
        if let direct = format.url.flatMap(URL.init(string:)) {
            url = direct
            if url.streamQueryValue("n") != nil, let cipher {
                url = try await cipher.transformN(in: url)
            }
        } else if let signatureCipher = format.signatureCipher ?? format.cipher {
            guard let cipher else { throw StreamCipherSolver.CipherError.malformedCipher }
            url = try await cipher.decipher(signatureCipher: signatureCipher)
        } else {
            throw StreamCipherSolver.CipherError.malformedCipher
        }
        // The streaming token binds the URL to the session that asked (`pot`).
        if let token = response.attachedPoToken {
            url = url.settingStreamQuery("pot", token.streamingDataToken)
        }
        let mime = format.mimeType ?? ""
        let expires = url.streamQueryValue("expire").flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
            ?? response.streamingData?.expiresInSeconds.flatMap(TimeInterval.init).map { now().addingTimeInterval($0) }
        return ExtractedStream(
            videoId: videoId,
            url: url,
            itag: format.itag,
            kbps: format.kbps,
            mimeType: mime,
            loudnessDb: response.loudnessDb(for: format),
            contentLength: url.streamQueryValue("clen").flatMap { Int64($0) } ?? format.contentLengthValue,
            approxDurationMs: format.approxDurationMsValue,
            clientName: profile.clientName,
            profileId: profile.id,
            headers: profile.mediaHeaders,
            expiresAt: expires,
            mintedAt: now()
        )
    }

    // MARK: - Nonces

    static let nonceAlphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")

    /// A fresh client-playback-nonce, identifying one play of one track.
    static func newCpn() -> String { randomToken(length: 16) }

    static func randomToken(length: Int) -> String {
        String((0..<length).map { _ in nonceAlphabet.randomElement()! })
    }
}
