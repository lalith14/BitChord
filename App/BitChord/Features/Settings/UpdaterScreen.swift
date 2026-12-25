// UpdaterScreen.swift — In-app updater: checks GitHub releases via AppUpdateService, verifies IPA size/SHA-256, and hands off to eSign, AltStore, SideStore, or TrollStore.
import CryptoKit
import OSLog
import SwiftUI
import UIKit

private let updateLog = Logger(subsystem: "com.music.bitchord", category: "Updater")

// MARK: - Models

private enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate(version: String)
    case updateAvailable(release: GitHubRelease, asset: GitHubAsset?)
    case downloading(progress: Double, writtenBytes: Int64, expectedBytes: Int64, release: GitHubRelease, asset: GitHubAsset)
    case verifying(release: GitHubRelease, asset: GitHubAsset)
    case downloaded(localURL: URL, release: GitHubRelease, asset: GitHubAsset)
    case error(message: String, releaseURL: String?)
}

private enum DirectInstaller: CaseIterable, Identifiable {
    case trollStore
    case altStore
    case sideStore

    var id: String { scheme }

    var label: String {
        switch self {
        case .trollStore: return "Install in TrollStore"
        case .altStore: return "Install in AltStore"
        case .sideStore: return "Install in SideStore"
        }
    }

    var symbol: String {
        switch self {
        case .trollStore: return "wand.and.stars"
        case .altStore: return "square.and.arrow.down.on.square"
        case .sideStore: return "arrow.triangle.2.circlepath.circle"
        }
    }

    var scheme: String {
        switch self {
        case .trollStore: return "apple-magnifier"
        case .altStore: return "altstore"
        case .sideStore: return "sidestore"
        }
    }

    private var candidateSchemes: [String] {
        switch self {
        case .altStore: return ["altstore", "altstore-classic"]
        case .trollStore, .sideStore: return [scheme]
        }
    }

    @MainActor
    func installURL(for remoteIPAURL: String) -> URL? {
        guard let encoded = remoteIPAURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }
        for candidate in candidateSchemes {
            if let probe = URL(string: "\(candidate)://"), UIApplication.shared.canOpenURL(probe),
               let full = URL(string: "\(candidate)://install?url=\(encoded)") {
                return full
            }
        }
        return nil
    }
}

// MARK: - UpdaterScreen

/// Settings → Updates → Check for Updates screen.
/// Fetches api.github.com/repos/K007-K/BitChord/releases/latest, downloads the IPA via
/// URLSessionDownloadTask with size + SHA-256 verification, and hands off to eSign / Files or
/// direct sideloader URL schemes when installed.
struct UpdaterScreen: View {
    @State private var state: UpdateState = .idle
    @State private var docController: UIDocumentInteractionControllerHolder?
    @State private var downloadController = IPADownloadController()

    private let updater = AppUpdateService.shared
    private var releasesPageURL: String { updater.releasesPageURL }
    private var currentVersion: String { updater.currentVersion }

    var body: some View {
        List {
            if !showingRelease {
                installedVersion
            }

            // State-driven body
            switch state {
            case .idle:
                Section {
                    Button {
                        Task { await checkForUpdates() }
                    } label: {
                        HStack {
                            Label("Check for Updates", systemImage: "arrow.clockwise")
                            Spacer()
                        }
                    }
                }

            case .checking:
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Checking for updates…")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

            case .upToDate(let version):
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("You're up to date", systemImage: "checkmark.seal.fill")
                            .font(.headline)
                            .foregroundStyle(.green)
                        Text("v\(version) is the latest release.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                Section {
                    Button {
                        Task { await checkForUpdates() }
                    } label: {
                        Label("Check Again", systemImage: "arrow.clockwise")
                    }
                }

            case .updateAvailable(let release, let asset):
                releaseHeaderSection(release: release, asset: asset)
                if let asset {
                    let installers = DirectInstaller.allCases.compactMap { installer in
                        installer.installURL(for: asset.browserDownloadURL).map { (installer, $0) }
                    }
                    if !installers.isEmpty {
                        Section {
                            ForEach(installers, id: \.0.id) { installer, url in
                                Button { UIApplication.shared.open(url) } label: {
                                    Label(installer.label, systemImage: installer.symbol)
                                }
                            }
                        }
                    }
                }
                ReleaseNotesSection(notes: UpdateReleaseNotes(release.body), url: releaseURL(for: release))
                    .id(release.tagName)

            case .downloading(let progress, let writtenBytes, let expectedBytes, _, let asset):
                Section(header: Text("Downloading Update")) {
                    VStack(alignment: .leading, spacing: 10) {
                        ProgressView(value: progress, total: 1.0)
                            .progressViewStyle(.linear)
                            .tint(.accentColor)
                        HStack {
                            Text("\(Int(progress * 100))% complete")
                            Spacer()
                            if expectedBytes > 0 {
                                Text("\(formatBytes(writtenBytes)) / \(formatBytes(expectedBytes))")
                            } else if asset.size > 0 {
                                Text("\(formatBytes(writtenBytes)) / \(formatBytes(asset.size))")
                            } else if writtenBytes > 0 {
                                Text(formatBytes(writtenBytes))
                            }
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)

                    Button("Cancel Download", role: .destructive) {
                        downloadController.cancel()
                    }
                }

            case .verifying:
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Verifying download integrity…")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

            case .downloaded(let url, let release, let asset):
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Download Complete", systemImage: "checkmark.circle.fill")
                            .font(.headline)
                            .foregroundStyle(.green)
                        Text("Verified \(asset.name) (\(formatBytes(asset.size))). Tap below to install with eSign or open in Files.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                Section {
                    Button {
                        openInInstaller(url: url)
                    } label: {
                        Label("Open in eSign / Files", systemImage: "arrow.up.forward.app.fill")
                            .font(.headline)
                    }
                    ShareLink(item: url) {
                        Label("Share / Save IPA", systemImage: "square.and.arrow.up")
                    }
                    ForEach(DirectInstaller.allCases) { installer in
                        if let directURL = installer.installURL(for: asset.browserDownloadURL) {
                            Button {
                                UIApplication.shared.open(directURL)
                            } label: {
                                Label(installer.label, systemImage: installer.symbol)
                            }
                        }
                    }
                    Button {
                        Task { await startDownload(release: release, asset: asset) }
                    } label: {
                        Label("Re-download IPA", systemImage: "arrow.clockwise")
                    }
                }

            case .error(let message, let releaseURL):
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Something went wrong", systemImage: "exclamationmark.triangle.fill")
                            .font(.headline)
                            .foregroundStyle(.orange)
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                Section {
                    Button {
                        Task { await checkForUpdates() }
                    } label: {
                        Label("Try Again", systemImage: "arrow.clockwise")
                    }
                    if let releaseURL, let url = URL(string: releaseURL) {
                        Link(destination: url) {
                            Label("Open Releases on GitHub", systemImage: "arrow.up.right")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .collectionsListBottomInset()
        .navigationTitle("Check for Updates")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            updater.dismissToast()
            if case .idle = state, let cached = updater.availableUpdate {
                state = .updateAvailable(release: cached.release, asset: cached.asset)
            }
            await checkForUpdates()
        }
        .onDisappear { downloadController.cancel() }
    }

    // MARK: - Subviews

    private var showingRelease: Bool {
        if case .updateAvailable = state { return true }
        return false
    }

    private var installedVersion: some View {
        Section {
            HStack(spacing: 14) {
                appIcon
                VStack(alignment: .leading, spacing: 2) {
                    Text("BitChord").font(.headline)
                    Text("Installed: v\(currentVersion)").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var appIcon: some View {
        Image(AppIconChoice(alternateName: UIApplication.shared.alternateIconName).preview)
            .resizable()
            .scaledToFit()
            .frame(width: 56, height: 56)
            .accessibilityHidden(true)
    }

    private func releaseURL(for release: GitHubRelease) -> URL? {
        if let url = URL(string: release.htmlURL), url.scheme == "https" { return url }
        return URL(string: releasesPageURL)
    }

    private func releaseHeaderSection(release: GitHubRelease, asset: GitHubAsset?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let version = release.tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        return Section {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    appIcon
                    VStack(alignment: .leading, spacing: 4) {
                        Text("BitChord v\(version)")
                            .font(.title2.bold())
                            .accessibilityAddTraits(.isHeader)
                        Text("Installed: v\(currentVersion)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                if let asset {
                    Button {
                        Task { await startDownload(release: release, asset: asset) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.down.circle.fill").accessibilityHidden(true)
                            Text(L10n.downloadNow)
                            if asset.size > 0 {
                                Text("· \(formatBytes(asset.size))")
                                    .font(.subheadline)
                                    .monospacedDigit()
                            }
                        }
                        .font(.headline)
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(Color(uiColor: .label), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("updater.download")
                } else {
                    Text("No IPA asset is attached to this release yet.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .liquidGlassSurface(in: shape, interactive: false)
            .background(LinearGradient(colors: [.indigo.opacity(0.32), .cyan.opacity(0.12), .clear],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: shape)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    // MARK: - Logic

    @MainActor
    private func checkForUpdates() async {
        state = .checking
        do {
            switch try await updater.checkForUpdates() {
            case .updateAvailable(let update):
                state = .updateAvailable(release: update.release, asset: update.asset)
            case .upToDate(let version):
                state = .upToDate(version: version)
            }
        } catch {
            updateLog.error("Failed checking for updates: \(error.localizedDescription, privacy: .public)")
            state = .error(message: error.localizedDescription, releaseURL: releasesPageURL)
        }
    }

    @MainActor
    private func startDownload(release: GitHubRelease, asset: GitHubAsset) async {
        guard !asset.browserDownloadURL.isEmpty, let url = URL(string: asset.browserDownloadURL) else {
            state = .error(
                message: "No IPA asset found in this release. Please check GitHub manually.",
                releaseURL: release.htmlURL.isEmpty ? releasesPageURL : release.htmlURL
            )
            return
        }
        state = .downloading(progress: 0, writtenBytes: 0, expectedBytes: asset.size, release: release, asset: asset)
        do {
            let localURL = try await downloadController.download(from: url, expectedSize: asset.size) { progress, written, expected in
                state = .downloading(
                    progress: progress,
                    writtenBytes: written,
                    expectedBytes: expected > 0 ? expected : asset.size,
                    release: release,
                    asset: asset
                )
            }
            state = .verifying(release: release, asset: asset)
            try await Self.verifyFile(at: localURL, expectedSize: asset.size, expectedSHA256: asset.expectedSHA256)
            state = .downloaded(localURL: localURL, release: release, asset: asset)
        } catch is CancellationError {
            state = .updateAvailable(release: release, asset: asset)
        } catch let urlError as URLError where urlError.code == .cancelled {
            state = .updateAvailable(release: release, asset: asset)
        } catch {
            updateLog.error("IPA download failed: \(error.localizedDescription, privacy: .public)")
            state = .error(
                message: "Download failed: \(error.localizedDescription)",
                releaseURL: release.htmlURL.isEmpty ? releasesPageURL : release.htmlURL
            )
        }
    }

    private static func verifyFile(at url: URL, expectedSize: Int64, expectedSHA256: String?) async throws {
        do {
            try await Task.detached(priority: .userInitiated) {
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                    let actualSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                if expectedSize > 0 && actualSize != expectedSize {
                    try? FileManager.default.removeItem(at: url)
                    throw AppUpdateError.sizeMismatch(actual: actualSize, expected: expectedSize)
                }
                if let expectedSHA256 {
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    var hasher = SHA256()
                    while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
                        hasher.update(data: chunk)
                    }
                    let actualHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                    if actualHex.lowercased() != expectedSHA256 {
                        try? FileManager.default.removeItem(at: url)
                        throw AppUpdateError.checksumMismatch
                    }
                }
            }.value
        } catch {
            updateLog.error("IPA integrity check failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    private func openInInstaller(url: URL) {
        let holder = UIDocumentInteractionControllerHolder(url: url)
        docController = holder
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) ?? (UIApplication.shared.connectedScenes.first as? UIWindowScene),
              let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first,
              let rootVC = Self.topViewController(from: window.rootViewController) else { return }
        let anchor = CGRect(x: rootVC.view.bounds.midX, y: rootVC.view.bounds.maxY - 80, width: 1, height: 1)
        holder.controller.presentOpenInMenu(from: anchor, in: rootVC.view, animated: true)
    }

    private static func topViewController(from root: UIViewController?) -> UIViewController? {
        var current = root
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

/// A compact overview with the complete user-facing changes one tap away.
private struct ReleaseNotesSection: View {
    let notes: UpdateReleaseNotes
    let url: URL?
    @State private var expanded = false

    var body: some View {
        Section {
            if !notes.highlights.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Label(L10n.whatsNew, systemImage: "sparkles")
                            .font(.title3.bold())
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        if notes.hasMore {
                            Button {
                                expanded.toggle()
                            } label: {
                                Label(expanded ? L10n.less : L10n.showAll,
                                      systemImage: expanded ? "chevron.up" : "chevron.down")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(minHeight: 44)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("updater.notes.toggle")
                        }
                    }
                    if expanded {
                        ForEach(notes.groups.indices, id: \.self) { index in
                            let group = notes.groups[index]
                            if !group.title.isEmpty {
                                Text(group.title).font(.headline).accessibilityAddTraits(.isHeader)
                            }
                            bullets(group.items)
                        }
                    } else {
                        bullets(notes.highlights, compact: true)
                    }
                }
                .padding(.vertical, 6)
            }
            ForEach(notes.warnings.indices, id: \.self) { index in
                let group = notes.warnings[index]
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text(group.title).font(.headline).accessibilityAddTraits(.isHeader)
                    }
                    ForEach(group.items.indices, id: \.self) { item in
                        let text = group.items[item]
                        Text(expanded || notes.highlights.isEmpty ? text : UpdateReleaseNotes.firstSentence(text))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }
            if let url {
                Link(destination: url) {
                    HStack {
                        Text(L10n.updateFullNotes)
                        Spacer()
                        Image(systemName: "arrow.up.right").accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.semibold))
                }
            }
        }
    }

    private func bullets(_ items: [String], compact: Bool = false) -> some View {
        ForEach(items.indices, id: \.self) { index in
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: "circle.fill")
                    .font(.system(size: 6))
                    .foregroundStyle(.secondary)
                    .baselineOffset(3)
                    .accessibilityHidden(true)
                Text(items[index])
                    .font(.subheadline)
                    .lineLimit(compact && items[index].count > 110 ? 3 : nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Helpers

private enum IPADownloadEvent {
    case progress(Double, Int64, Int64)
    case finished(URL)
    case failed(Error)
}

/// Drives native URLSessionDownloadTask transfers with 1% throttled progress updates and cancellation.
@MainActor
private final class IPADownloadController {
    private var activeSession: URLSession?
    private var activeTask: URLSessionDownloadTask?
    private var activeContinuation: AsyncStream<IPADownloadEvent>.Continuation?

    func cancel() {
        activeTask?.cancel()
        activeSession?.invalidateAndCancel()
        activeTask = nil
        activeSession = nil
        activeContinuation?.yield(.failed(CancellationError()))
        activeContinuation?.finish()
        activeContinuation = nil
    }

    func download(
        from remoteURL: URL,
        expectedSize: Int64,
        onProgress: @MainActor (Double, Int64, Int64) -> Void
    ) async throws -> URL {
        do {
            cancel()
            let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            // Remove older downloaded IPAs so storage doesn't grow across releases.
            if let existing = try? FileManager.default.contentsOfDirectory(at: docsDir, includingPropertiesForKeys: nil) {
                for url in existing where url.pathExtension.lowercased() == "ipa" {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            let fileName = remoteURL.lastPathComponent.isEmpty ? "BitChord.ipa" : remoteURL.lastPathComponent
            let destURL = docsDir.appendingPathComponent(fileName)

            let config = URLSessionConfiguration.default
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 120
            config.timeoutIntervalForResource = 1_200
            config.waitsForConnectivity = true

            let (stream, cont) = AsyncStream<IPADownloadEvent>.makeStream()
            let delegate = IPADownloadDelegate(
                destination: destURL,
                fallbackExpectedSize: expectedSize,
                eventContinuation: cont
            )
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            let task = session.downloadTask(with: remoteURL)

            activeSession = session
            activeTask = task
            activeContinuation = cont
            defer {
                session.finishTasksAndInvalidate()
                if activeSession === session { activeSession = nil }
                if activeTask === task { activeTask = nil }
                activeContinuation = nil
            }

            task.resume()

            for await event in stream {
                switch event {
                case .progress(let p, let written, let expected):
                    onProgress(min(max(p, 0), 0.99), written, expected)
                case .finished(let url):
                    return url
                case .failed(let error):
                    throw error
                }
            }
            throw CancellationError()
        } catch {
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                updateLog.error("IPADownloadController failed: \(error.localizedDescription, privacy: .public)")
            }
            throw error
        }
    }
}

private final class IPADownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let destination: URL
    private let fallbackExpectedSize: Int64
    private let eventContinuation: AsyncStream<IPADownloadEvent>.Continuation
    private var lastReportedPercent = -1

    init(
        destination: URL,
        fallbackExpectedSize: Int64,
        eventContinuation: AsyncStream<IPADownloadEvent>.Continuation
    ) {
        self.destination = destination
        self.fallbackExpectedSize = fallbackExpectedSize
        self.eventContinuation = eventContinuation
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData _: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : fallbackExpectedSize
        guard expected > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(expected)
        let percent = Int((fraction * 100.0).rounded(.down))
        // Throttle yields to 1% boundaries so MainActor SwiftUI updates stay smooth.
        guard percent != lastReportedPercent else { return }
        lastReportedPercent = percent
        eventContinuation.yield(.progress(fraction, totalBytesWritten, expected))
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            eventContinuation.yield(.finished(destination))
        } catch {
            eventContinuation.yield(.failed(error))
        }
        eventContinuation.finish()
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard let error else { return }
        eventContinuation.yield(.failed(error))
        eventContinuation.finish()
    }
}

/// Keeps UIDocumentInteractionController alive while the share/open-in sheet is open.
private final class UIDocumentInteractionControllerHolder: NSObject, UIDocumentInteractionControllerDelegate {
    let controller: UIDocumentInteractionController

    init(url: URL) {
        controller = UIDocumentInteractionController(url: url)
        super.init()
        controller.delegate = self
        controller.uti = "com.apple.itunes.ipa"
    }
}
