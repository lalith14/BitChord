// Manages the single now-playing ActivityKit Live Activity lifecycle with serialized updates and throttling.

#if canImport(ActivityKit)
import ActivityKit
#endif
import BitChordCore
import Foundation
import UIKit

/// Coordinates Dynamic Island & Lock Screen Live Activities with ``WidgetSnapshotObserver``.
@MainActor
final class LiveActivityController {
    private let settings: AppSettings

    #if canImport(ActivityKit)
    private var currentActivity: Activity<PlaybackLiveActivityAttributes>?
    private var lastPushedState: PlaybackLiveActivityAttributes.ContentState?
    private var lastArtworkURL: String?
    private var artworkRevision = 0
    /// The last cover status logged ("<song>|sent|<size>" or "<song>|none|<reason>"), so the log
    /// gets a line when it changes rather than on every update.
    private var lastCoverReport: String?
    /// Small copies of the playing song's cover, largest first, for the update to carry when the
    /// shared folder can't (see ``PlaybackLiveActivityAttributes/ContentState/thumbnail``).
    private var thumbnails: (url: String, copies: [Data])?
    private var thumbnailURLInFlight: String?
    private var thumbnailTask: Task<Void, Never>?
    /// The latest sync's arguments, to send again once the small cover is made.
    private var lastSync: (snapshot: NowPlayingSnapshot, hasVerifiedArtwork: Bool)?
    private var dismissedVideoId: String?

    private enum Desired: Equatable {
        case end
        case active(PlaybackLiveActivityAttributes.ContentState)
    }

    private var desiredUpdate: Desired?
    private var workerTask: Task<Void, Never>?
    #endif

    init(settings: AppSettings) {
        self.settings = settings
        #if canImport(ActivityKit)
        if !settings.liveActivityEnabled {
            Task { @MainActor [weak self] in
                self?.end()
            }
        }
        #endif
    }

    /// ActivityKit drops an update whose data passes 4 KB; the update's JSON is held under this,
    /// leaving room for however ActivityKit encodes it on its side.
    static let updateBudgetBytes = 3_300

    /// What the update carries for the cover, for the log.
    private enum CoverPlan {
        case file(String)
        case copy(pixels: Int, bytes: Int, updateBytes: Int)
        case tooBig(updateBytes: Int)
        case making
        case missing(String)
    }

    /// Logs how this update carries the cover, and if not why, once per change: the file in the
    /// shared App Group folder when the app could save it there, otherwise a small copy inside the
    /// update itself (a signer that strips the App Group leaves no folder).
    private func reportCover(of snapshot: NowPlayingSnapshot, _ plan: CoverPlan) {
        let group = SharedConstants.appGroup
        let folder = NowPlayingSnapshot.containerURL == nil
            ? "the shared folder \(group) can't be opened (a signer may have blocked it)"
            : "the cover isn't saved in the shared folder \(group) yet"
        let report: String
        let line: String
        switch plan {
        case .file(let file):
            let url = NowPlayingSnapshot.containerURL?.appending(path: file)
            let bytes = url.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? 0
            report = "\(snapshot.videoId)|file|\(bytes)"
            line = bytes > 0
                ? "cover sent with the update: \(file), \(bytes / 1_024) KB in the shared folder \(group)"
                : "cover named in the update (\(file)) but the file isn't in the shared folder \(group)"
        case .copy(let pixels, let bytes, let updateBytes):
            report = "\(snapshot.videoId)|copy|\(pixels)"
            line = "cover sent inside the update: \(pixels)×\(pixels) px, \(bytes) bytes; whole update "
                + "\(updateBytes) bytes (kept under \(Self.updateBudgetBytes), Apple's limit is 4 KB). Why not the "
                + "shared folder: \(folder)"
        case .tooBig(let updateBytes):
            report = "\(snapshot.videoId)|toobig"
            line = "cover left out: even the smallest copy made the update \(updateBytes) bytes, over "
                + "\(Self.updateBudgetBytes); sent without a picture rather than risk Apple dropping it"
        case .making:
            report = "\(snapshot.videoId)|making"
            line = "no cover in the update yet: making the small copy (\(folder))"
        case .missing(let reason):
            report = "\(snapshot.videoId)|none|\(reason)"
            line = "no cover in the update: \(reason)"
        }
        guard report != lastCoverReport else { return }
        lastCoverReport = report
        TrackLog.d("LiveActivity", line, about: snapshot.videoId)
    }

    /// Starts making the small copies of `raw`'s cover, then sends the latest update again with one.
    private func makeThumbnails(for raw: String) {
        guard thumbnailURLInFlight != raw else { return }
        thumbnailURLInFlight = raw
        thumbnailTask?.cancel()
        thumbnailTask = Task { @MainActor [weak self] in
            let copies = await Self.thumbnailCopies(of: raw)
            guard let self, !Task.isCancelled, self.thumbnailURLInFlight == raw else { return }
            self.thumbnailURLInFlight = nil
            self.thumbnails = (raw, copies)
            if copies.isEmpty {
                TrackLog.w("LiveActivity", "couldn't make the small cover: it didn't download",
                           about: self.lastSync?.snapshot.videoId)
            }
            if let last = self.lastSync, last.snapshot.artworkURL == raw {
                self.sync(snapshot: last.snapshot, hasVerifiedArtwork: last.hasVerifiedArtwork, artworkJustSaved: false)
            }
        }
    }

    /// Square JPEGs of the cover, largest first: the update takes the largest that fits the budget.
    private nonisolated static func thumbnailCopies(of raw: String) async -> [Data] {
        guard let url = URL(string: raw), let image = await ArtworkImageCache.shared.image(for: url) else { return [] }
        // Larger rungs first for the bigger, iOS-sized cover (62 points): the update takes the
        // largest that still fits Apple's limit, and the log line says which ("cover … px").
        let ladder: [(side: Int, quality: CGFloat)] = [(120, 0.4), (104, 0.42), (88, 0.45), (72, 0.5), (64, 0.5),
                                                        (56, 0.45), (48, 0.4), (40, 0.35)]
        return ladder.compactMap { square(image, side: $0.side)?.jpegData(compressionQuality: $0.quality) }
    }

    private nonisolated static func square(_ image: UIImage, side: Int) -> UIImage? {
        let width = image.size.width, height = image.size.height
        guard width > 0, height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let edge = CGFloat(side)
        let scale = max(edge / width, edge / height)
        let drawn = CGSize(width: width * scale, height: height * scale)
        return UIGraphicsImageRenderer(size: CGSize(width: edge, height: edge), format: format).image { _ in
            image.draw(in: CGRect(x: (edge - drawn.width) / 2, y: (edge - drawn.height) / 2,
                                  width: drawn.width, height: drawn.height))
        }
    }

    /// Synchronizes the Live Activity with the latest widget snapshot (or ends it if nil/disabled).
    func sync(snapshot: NowPlayingSnapshot?, hasVerifiedArtwork: Bool, artworkJustSaved: Bool) {
        #if canImport(ActivityKit)
        guard #available(iOS 17.0, *) else { return }
        guard settings.liveActivityEnabled, let snapshot else {
            schedule(.end)
            return
        }

        if let dismissedVideoId, dismissedVideoId != snapshot.videoId {
            self.dismissedVideoId = nil
        }

        let alreadyActive = currentActivity != nil || !Activity<PlaybackLiveActivityAttributes>.activities.isEmpty
        // Do not pop up a Live Activity on cold launch for a restored paused queue before the user plays.
        if !snapshot.isPlaying && !alreadyActive && lastPushedState == nil {
            return
        }

        lastSync = (snapshot, hasVerifiedArtwork)
        let verifiedArtwork: String? = hasVerifiedArtwork ? snapshot.artworkFileName : nil
        if artworkJustSaved || (verifiedArtwork != nil && snapshot.artworkURL != lastArtworkURL) {
            artworkRevision &+= 1
            lastArtworkURL = snapshot.artworkURL
        } else if verifiedArtwork == nil {
            lastArtworkURL = nil
        }

        var candidate = PlaybackLiveActivityAttributes.ContentState(
            videoId: snapshot.videoId,
            title: snapshot.title,
            artist: snapshot.artist,
            albumName: snapshot.albumName,
            artworkFileName: verifiedArtwork,
            artworkRevision: artworkRevision,
            isPlaying: snapshot.isPlaying,
            isLiked: snapshot.isLiked,
            hasNext: snapshot.hasNext,
            hasPrevious: snapshot.hasPrevious,
            positionMs: snapshot.positionMs,
            durationMs: snapshot.durationMs,
            updatedAt: snapshot.updatedAt,
            outputName: snapshot.outputName,
            playbackStatus: snapshot.playbackStatus,
            statusMessage: snapshot.statusMessage,
            isExplicit: snapshot.isExplicit,
            qualityLabel: snapshot.qualityLabel
        )

        // The cover: the shared folder's file, or failing that the largest small copy that keeps the
        // update under budget.
        if let verifiedArtwork {
            reportCover(of: snapshot, .file(verifiedArtwork))
        } else if let raw = snapshot.artworkURL {
            if let thumbnails, thumbnails.url == raw {
                if thumbnails.copies.isEmpty {
                    reportCover(of: snapshot, .missing("the small cover couldn't be made"))
                } else {
                    var smallest = 0
                    for copy in thumbnails.copies {
                        candidate.thumbnail = copy
                        let bytes = (try? JSONEncoder().encode(candidate).count) ?? .max
                        smallest = bytes
                        if bytes <= Self.updateBudgetBytes {
                            let side = UIImage(data: copy).map { Int($0.size.width) } ?? 0
                            reportCover(of: snapshot, .copy(pixels: side, bytes: copy.count, updateBytes: bytes))
                            break
                        }
                        candidate.thumbnail = nil
                    }
                    if candidate.thumbnail == nil { reportCover(of: snapshot, .tooBig(updateBytes: smallest)) }
                }
            } else {
                reportCover(of: snapshot, .making)
                makeThumbnails(for: raw)
            }
        } else {
            reportCover(of: snapshot, .missing("the song has no cover address"))
        }

        if let previous = lastPushedState, !shouldPush(next: candidate, over: previous), alreadyActive {
            return
        }
        schedule(.active(candidate))
        #endif
    }

    /// The app is open again, so iOS takes updates again: sends what it refused meanwhile. Nothing
    /// else would before the next change of song, and the card went on showing the old one.
    func appBecameActive() {
        #if canImport(ActivityKit)
        guard #available(iOS 17.0, *), settings.liveActivityEnabled, desiredUpdate == nil,
              let state = lastPushedState, let activity = currentActivity,
              activity.activityState == .active || activity.activityState == .stale else { return }
        let held = activity.content.state
        guard held != state || activity.activityState == .stale else { return }
        TrackLog.i("LiveActivity", "app open again: iOS had kept '\(held.title)' (\(activity.activityState)); "
            + "sending '\(state.title)' again", about: state.videoId)
        schedule(.active(state))
        #endif
    }

    /// Immediately ends any running Live Activity (for example when turned off in Settings).
    func end() {
        #if canImport(ActivityKit)
        guard #available(iOS 17.0, *) else { return }
        dismissedVideoId = nil
        schedule(.end)
        #endif
    }

    /// Awaits immediate dismissal of every active Live Activity before process termination completes.
    func endAllImmediately() async {
        #if canImport(ActivityKit)
        guard #available(iOS 17.0, *) else { return }
        dismissedVideoId = nil
        desiredUpdate = nil
        workerTask?.cancel()
        workerTask = nil
        for activity in Activity<PlaybackLiveActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        currentActivity = nil
        lastPushedState = nil
        #endif
    }

    #if canImport(ActivityKit)
    @available(iOS 17.0, *)
    private func shouldPush(
        next: PlaybackLiveActivityAttributes.ContentState,
        over previous: PlaybackLiveActivityAttributes.ContentState
    ) -> Bool {
        if next.videoId != previous.videoId
            || next.title != previous.title
            || next.artist != previous.artist
            || next.albumName != previous.albumName
            || next.artworkFileName != previous.artworkFileName
            || next.artworkRevision != previous.artworkRevision
            || next.isPlaying != previous.isPlaying
            || next.isLiked != previous.isLiked
            || next.hasNext != previous.hasNext
            || next.hasPrevious != previous.hasPrevious
            || next.durationMs != previous.durationMs
            || next.outputName != previous.outputName
            || next.playbackStatus != previous.playbackStatus
            || next.statusMessage != previous.statusMessage
            || next.isExplicit != previous.isExplicit
            || next.qualityLabel != previous.qualityLabel
            || next.thumbnail != previous.thumbnail {
            return true
        }
        let elapsed = previous.isPlaying ? max(0, next.updatedAt.timeIntervalSince(previous.updatedAt)) : 0
        if next.isPlaying, elapsed >= 2.0 {
            return true
        }
        let expectedMs = min(previous.durationMs, max(0, previous.positionMs + Int64(elapsed * 1_000)))
        return abs(expectedMs - next.positionMs) > 1_500
    }

    @available(iOS 17.0, *)
    private func schedule(_ update: Desired) {
        desiredUpdate = update
        guard workerTask == nil else { return }
        workerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.workerTask = nil }
            while let next = self.desiredUpdate {
                self.desiredUpdate = nil
                await self.apply(next)
            }
        }
    }

    @available(iOS 17.0, *)
    private func apply(_ desired: Desired) async {
        do {
            try await performApply(desired)
        } catch {
            TrackLog.w("LiveActivity", "Live Activity update failed: \(error.localizedDescription)")
        }
    }

    @available(iOS 17.0, *)
    private func performApply(_ desired: Desired) async throws {
        if let current = currentActivity {
            if current.activityState == .dismissed {
                dismissedVideoId = current.content.state.videoId
                currentActivity = nil
                lastPushedState = nil
            } else if current.activityState == .ended {
                currentActivity = nil
                lastPushedState = nil
            }
        }

        let existing = Activity<PlaybackLiveActivityAttributes>.activities
        if currentActivity == nil {
            currentActivity = existing.first { $0.activityState == .active || $0.activityState == .stale }
        }

        let authEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
        guard authEnabled, case .active(let state) = desired, settings.liveActivityEnabled else {
            for activity in existing {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            currentActivity = nil
            lastPushedState = nil
            return
        }

        // End any orphan duplicate activities before updating or requesting.
        for extra in existing where extra.id != currentActivity?.id {
            await extra.end(nil, dismissalPolicy: .immediate)
        }

        let staleDate = staleDeadline(for: state)
        let content = ActivityContent(state: state, staleDate: staleDate)
        if let activity = currentActivity {
            let newSong = lastPushedState?.videoId != state.videoId
            logUpdate(state, over: lastPushedState, starting: false)
            await activity.update(content)
            lastPushedState = state
            if newSong { verifySongChange(on: activity, to: state, content: content) }
            return
        }

        // Swiped away for this song: it stays away, and the log says nothing started.
        guard dismissedVideoId != state.videoId else { return }
        logUpdate(state, over: lastPushedState, starting: true)
        let activity = try Activity.request(
            attributes: PlaybackLiveActivityAttributes(),
            content: content,
            pushType: nil
        )
        currentActivity = activity
        lastPushedState = state
        TrackLog.i("LiveActivity", "Live Activity started with iOS's player layout (build 29): 62-point cover, "
            + "17-point song and artist, wave mark, 6-point bar, big buttons; Lock Screen card on grey glass",
                   about: state.videoId)
    }

    /// After a new song is sent: whether iOS now holds it. On 21 Dec the app sent 'Poongatre
    /// Poongatre' (log: "update: ...") with the phone locked, yet the Lock Screen card kept the song
    /// before it for minutes, and nothing in the log could say whether iOS had taken the update. Read
    /// back 3 s later: if iOS still holds an older song, send the update once more and log both, with
    /// the app's foreground/background state, so the next log shows exactly where it went missing.
    @available(iOS 17.0, *)
    private func verifySongChange(on activity: Activity<PlaybackLiveActivityAttributes>,
                                  to state: PlaybackLiveActivityAttributes.ContentState,
                                  content: ActivityContent<PlaybackLiveActivityAttributes.ContentState>) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, self.lastPushedState?.videoId == state.videoId, self.currentActivity?.id == activity.id else { return }
            let held = activity.content.state
            let where_: String = UIApplication.shared.applicationState == .active ? "app open" : "app in background"
            let phase = "\(activity.activityState)"
            if held.videoId == state.videoId {
                TrackLog.d("LiveActivity", "iOS holds the new song '\(state.title)' (\(where_), activity \(phase))", about: state.videoId)
                return
            }
            TrackLog.w("LiveActivity", "iOS still holds '\(held.title)' 3 s after '\(state.title)' was sent (\(where_), activity \(phase)); sending it again",
                       about: state.videoId)
            await activity.update(content)
            try? await Task.sleep(for: .seconds(3))
            let again = activity.content.state
            TrackLog.i("LiveActivity", again.videoId == state.videoId
                ? "second send worked: iOS now holds '\(state.title)'"
                : "second send didn't take either: iOS still holds '\(again.title)' (\(where_), activity \(activity.activityState))",
                about: state.videoId)
        }
    }

    /// One line per change a listener would notice (a new song, play or pause, loading, a seek, the
    /// quality tag), not per routine refresh of the bar: what a shared log needs to show that the
    /// Live Activity's clock and the player agree. "Clock runs on the phone" means iOS ticks the time
    /// itself from this update on, with no further updates from the app.
    @available(iOS 17.0, *)
    private func logUpdate(_ state: PlaybackLiveActivityAttributes.ContentState,
                           over previous: PlaybackLiveActivityAttributes.ContentState?, starting: Bool) {
        let face = WidgetFace(state.asSnapshot(), at: state.updatedAt)
        if let previous, !starting, previous.videoId == state.videoId, previous.isPlaying == state.isPlaying,
           previous.playbackStatus == state.playbackStatus, previous.qualityLabel == state.qualityLabel {
            let expected = previous.isPlaying && previous.playbackStatus == "playing"
                ? previous.positionMs + Int64(max(0, state.updatedAt.timeIntervalSince(previous.updatedAt)) * 1_000)
                : previous.positionMs
            guard abs(expected - state.positionMs) > 1_500 else { return }
        }
        let clock = face.timerInterval != nil ? "clock runs on the phone" : "clock stopped (\(state.playbackStatus ?? "unknown"))"
        TrackLog.d("LiveActivity", (starting ? "started: " : "update: ")
            + "'\(state.title)' at \(face.elapsedText) of \(face.durationText), \(clock)"
            + (state.qualityLabel.map { ", \($0)" } ?? "")
            + (face.timerInterval != nil ? "; island ring running, \(face.remainingText) left"
                : "; island ring still at \(face.remainingText) left"), about: state.videoId)
    }

    /// When the song sent is over. iOS doesn't let an app that plays audio change its Live Activity
    /// from the background (its log, as developers quote it in Apple's forums: "only playing
    /// background media so is forbidden to update activity"; on 2026-12-24, 36 of the 51 songs sent
    /// that way didn't take). It does redraw it by itself at this moment, and the widget then shows
    /// the app's name in place of a song that has ended.
    @available(iOS 17.0, *)
    private func staleDeadline(for state: PlaybackLiveActivityAttributes.ContentState) -> Date? {
        if state.isPlaying, state.durationMs > 0 {
            let remaining = max(0, Double(state.durationMs - state.positionMs) / 1_000)
            return state.updatedAt.addingTimeInterval(remaining + 3)
        }
        return nil
    }
    #endif
}
