// Shared GitHub Releases update checker powering both the launch toast notification and Settings updater.

import Foundation
import Observation
import os

private let updateServiceLog = Logger(subsystem: "com.music.bitchord", category: "AppUpdateService")

/// GitHub Release payload decoded from the repository's latest release endpoint.
struct GitHubRelease: Decodable, Equatable {
    let tagName: String
    let name: String
    let body: String?
    let htmlURL: String
    let assets: [GitHubAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case name, body, assets
    }
}

/// A release's version and build: "lalith-1.8.0-47-bbdb3b4", as publish-ipa.yml tags them, or "v1.8.0".
struct ReleaseVersion: Equatable, CustomStringConvertible {
    let number: String
    let build: Int?

    init(number: String, build: Int?) {
        self.number = number
        self.build = build
    }

    init(tag: String) {
        let parts = tag.split(separator: "-").map(String.init)
        // Not every tag with a dash in it: "v1.8.0-beta2" is a version number as it stands.
        if parts.count >= 3, parts[0].first?.isLetter == true, parts[1].first?.isNumber == true, let build = Int(parts[2]) {
            self.init(number: parts[1], build: build)
        } else {
            self.init(number: tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV")), build: nil)
        }
    }

    var description: String { build.map { "\(number) (\($0))" } ?? number }
}

/// Separates the reader-facing parts of a GitHub release from packaging and contributor details.
struct UpdateReleaseNotes {
    struct Group {
        var title: String
        var items: [String] = []
        var isWarning: Bool {
            title.range(of: #"(?i)^(known issues?|important|breaking changes?|before (you )?updating)\b"#,
                        options: .regularExpression) != nil
        }
    }

    let groups: [Group]
    let warnings: [Group]
    let highlights: [String]

    var hasMore: Bool {
        groups.flatMap(\.items) != highlights || highlights.contains { $0.count > 110 }
            || warnings.contains { $0.items.contains { Self.firstSentence($0) != $0 } }
    }

    init(_ body: String?) {
        let parsed = Self.groups(from: body ?? "")
        let topics = parsed.filter { !$0.isWarning }
        groups = topics
        warnings = parsed.filter(\.isWarning)
        // Keep the author's order when they supply a concise overview.
        if let summary = topics.first(where: { ["highlights", "what’s new", "what's new"].contains($0.title.lowercased()) }) {
            highlights = Array(summary.items.prefix(4))
            return
        }

        // Older releases mix setup steps and technical detail with changes. Sample each topic
        // before filling spare places, keeping questions and their answers together in Show all.
        let choices = topics.map { topic in topic.items.compactMap(Self.highlight) }
        var preview = Array(choices.compactMap(\.first).prefix(3))
        for line in choices.joined() {
            guard preview.count < 3 else { break }
            if !preview.contains(line) { preview.append(line) }
        }
        highlights = preview.isEmpty ? Array(topics.flatMap(\.items).prefix(2)) : preview
    }

    private static func highlight(_ text: String) -> String? {
        var sentence = firstSentence(text)
        guard !sentence.hasSuffix("?"), !sentence.hasSuffix(":"), !sentence.contains("→"),
              sentence.range(of: #"(?i)\b(api key|fallback|commit|refactor|implementation)\b"#,
                             options: .regularExpression) == nil else { return nil }
        if sentence.count > 110,
           let nextAction = sentence.range(of: #", (set|choose|enable|disable|customize|adjust|switch|manage|search|sort)\b"#,
                                           options: .regularExpression) {
            sentence = String(sentence[..<nextAction.lowerBound]) + "."
        }
        return sentence.count <= 110 ? sentence : nil
    }

    static func firstSentence(_ text: String) -> String {
        var sentence = text
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .bySentences) { value, _, _, stop in
            sentence = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? text
            stop = true
        }
        return sentence
    }

    private static func groups(from body: String) -> [Group] {
        guard !body.isEmpty else { return [] }
        do {
            let document = try AttributedString(markdown: body)
            var groups = [Group(title: "")]
            var skipSection = false
            // Read paragraphs as units so nested bullets, emphasis and links never expose markup.
            for (intent, range) in document.runs[\.presentationIntent] {
                guard let kind = intent?.components.first?.kind else { continue }
                let line = clean(String(document[range].characters))
                switch kind {
                case .header:
                    skipSection = line.range(of: #"(?i)^(ipa\b|sha-?256|checksums?|download( links?)?|install(ation)?|how to install|assets|credits|contributors|new contributors|technical details|full changelog)\b"#,
                                             options: .regularExpression) != nil
                    let versionTitle = line.range(of: #"(?i)^(BitChord\b|changes in\b|release\b|v?\d+\.\d+)"#,
                                                  options: .regularExpression) != nil
                    groups.append(Group(title: versionTitle ? "" : line))
                case .paragraph:
                    guard !skipSection, !line.isEmpty,
                          line.range(of: #"(?i)^(download\b.*\.ipa|sign the ipa|full changelog|thanks to|sha-?256|[0-9a-f]{64}\b)"#,
                                     options: .regularExpression) == nil else { continue }
                    groups[groups.count - 1].items.append(line)
                default:
                    continue
                }
            }
            return groups.filter { !$0.items.isEmpty }
        } catch {
            updateServiceLog.warning("Could not parse update notes: \(error.localizedDescription)")
            return []
        }
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)\s+thanks to @.*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\s*(?:\([0-9a-f]{7,40}\)|\(?#\d+\)?|https?://\S+)"#,
                                  with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Downloadable release asset metadata including SHA-256 digest and upload state.
struct GitHubAsset: Decodable, Equatable {
    let name: String
    let browserDownloadURL: String
    let size: Int64
    let state: String?
    let digest: String?

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size, state, digest
    }

    var expectedSHA256: String? {
        guard let digest else { return nil }
        let clean = digest.hasPrefix("sha256:") ? String(digest.dropFirst(7)) : digest
        return clean.count == 64 ? clean.lowercased() : nil
    }
}

/// Errors raised while querying or verifying GitHub Releases updates.
enum AppUpdateError: LocalizedError {
    case invalidURL
    case badResponse(Int)
    case fileWrite
    case sizeMismatch(actual: Int64, expected: Int64)
    case checksumMismatch

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid GitHub API URL."
        case .badResponse(let code):
            return "GitHub returned HTTP \(code). Check your internet connection."
        case .fileWrite:
            return "Could not write the downloaded file to disk."
        case .sizeMismatch:
            return "Downloaded IPA size does not match the release."
        case .checksumMismatch:
            return "Downloaded IPA failed its SHA-256 verification."
        }
    }
}

/// Polls GitHub Releases for newer builds once per launch and drives the in-app update toast and Settings screen.
@MainActor
@Observable
final class AppUpdateService {
    static let shared = AppUpdateService()

    struct AvailableUpdate: Equatable {
        let version: String
        let release: GitHubRelease
        let asset: GitHubAsset?
    }

    enum CheckResult: Equatable {
        case upToDate(version: String)
        case updateAvailable(AvailableUpdate)
    }

    /// The repository these builds are published from. The original project's releases are a different
    /// app under the same name: installing one over this build would take this build's changes away.
    static let repository = "lalith14/BitChord"
    let apiURL = "https://api.github.com/repos/\(repository)/releases/latest"
    let releasesPageURL = "https://github.com/\(repository)/releases/latest"

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    var installed: ReleaseVersion {
        ReleaseVersion(number: currentVersion,
                       build: (Bundle.main.infoDictionary?["CFBundleVersion"] as? String).flatMap { Int($0) })
    }

    private(set) var availableUpdate: AvailableUpdate?
    private(set) var activeToastVersion: String?
    @ObservationIgnored private var checkedThisLaunch = false
    private static let reminderKey = "app_update_snooze"
    private static let reminderInterval: TimeInterval = 24 * 60 * 60

    private init() {}

    /// Keep the latest release available in Settings even when its launch reminder is paused.
    func checkOnLaunch() async {
        guard !checkedThisLaunch else { return }
        checkedThisLaunch = true
        do {
            if case .updateAvailable(let update) = try await checkForUpdates() {
                showLaunchToastIfNeeded(for: update.version)
            }
        } catch {
            updateServiceLog.error("Launch update check failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Queries GitHub Releases and compares the latest tag against the installed version.
    func checkForUpdates() async throws -> CheckResult {
        do {
            let release = try await fetchLatestRelease()
            let latest = ReleaseVersion(tag: release.tagName)
            if isNewer(latest, than: installed) {
                let asset = selectIPAAsset(from: release)
                let update = AvailableUpdate(version: latest.description, release: release, asset: asset)
                availableUpdate = update
                return .updateAvailable(update)
            }
            availableUpdate = nil
            return .upToDate(version: latest.description)
        } catch {
            updateServiceLog.error("checkForUpdates failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    func showLaunchToastIfNeeded(for version: String) {
        let reminder = UserDefaults.standard.dictionary(forKey: Self.reminderKey)
        if let dismissedAt = reminder?[version] as? Date,
           (0..<Self.reminderInterval).contains(Date().timeIntervalSince(dismissedAt)) {
            return
        }
        activeToastVersion = version
    }

    /// Only an explicit reminder request should persist across launches.
    func remindMeLater() {
        guard let version = activeToastVersion else { return }
        UserDefaults.standard.set([version: Date()], forKey: Self.reminderKey)
        dismissToast()
    }

    func dismissToast() {
        activeToastVersion = nil
    }

    func fetchLatestRelease() async throws -> GitHubRelease {
        do {
            guard let url = URL(string: apiURL) else {
                throw AppUpdateError.invalidURL
            }
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 30
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("BitChord-iOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw AppUpdateError.badResponse((response as? HTTPURLResponse)?.statusCode ?? 0)
            }
            return try JSONDecoder().decode(GitHubRelease.self, from: data)
        } catch {
            updateServiceLog.error("fetchLatestRelease error: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    func selectIPAAsset(from release: GitHubRelease) -> GitHubAsset? {
        release.assets.first(where: {
            $0.name.lowercased().hasSuffix(".ipa") && ($0.state == nil || $0.state == "uploaded")
        }) ?? release.assets.first(where: { $0.name.lowercased().hasSuffix(".ipa") })
    }

    /// By version, then by build: every build here keeps the original's version number.
    func isNewer(_ latest: ReleaseVersion, than current: ReleaseVersion) -> Bool {
        if isNewer(latest.number, than: current.number) { return true }
        guard !isNewer(current.number, than: latest.number),
              let new = latest.build, let old = current.build else { return false }
        return new > old
    }

    /// Numeric dotted comparison matching Android's AppUpdateChecker: pre-release builds (-betaN)
    /// rank below a plain release of the same numbers.
    func isNewer(_ latestRaw: String, than currentRaw: String) -> Bool {
        let latest = parseVersion(latestRaw)
        let current = parseVersion(currentRaw)
        let count = max(latest.parts.count, current.parts.count)
        for i in 0..<count {
            let a = i < latest.parts.count ? latest.parts[i] : 0
            let b = i < current.parts.count ? current.parts[i] : 0
            if a != b { return a > b }
        }
        return current.isPreRelease && !latest.isPreRelease
    }

    private func parseVersion(_ raw: String) -> (parts: [Int], isPreRelease: Bool) {
        let dash = raw.firstIndex(of: "-")
        let base = dash.map { String(raw[..<$0]) } ?? raw
        let parts = base.split(separator: ".").map { Int($0) ?? 0 }
        return (parts, dash != nil)
    }
}
