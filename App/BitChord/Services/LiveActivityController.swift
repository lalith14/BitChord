// Manages the single now-playing ActivityKit Live Activity lifecycle with serialized updates and throttling.

#if canImport(ActivityKit)
import ActivityKit
#endif
import BitChordCore
import Foundation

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

    /// Logs whether this update carries the cover, and if not why, once per change: the Live
    /// Activity reads the cover from the shared App Group folder, so a missing picture is either a
    /// cover the app hasn't saved there yet or a folder it can't reach (a signer that blocks it).
    private func reportCover(of snapshot: NowPlayingSnapshot, sending file: String?) {
        let report: String
        let line: String
        let group = SharedConstants.appGroup
        if let file {
            let url = NowPlayingSnapshot.containerURL?.appending(path: file)
            let bytes = url.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? 0
            report = "\(snapshot.videoId)|sent|\(bytes)"
            line = bytes > 0
                ? "cover sent with the update: \(file), \(bytes / 1_024) KB in the shared folder \(group)"
                : "cover named in the update (\(file)) but the file isn't in the shared folder \(group)"
        } else {
            let reason: String
            if snapshot.artworkURL == nil {
                reason = "the song has no cover address"
            } else if NowPlayingSnapshot.containerURL == nil {
                reason = "the shared folder \(group) can't be opened (a signer may have blocked it)"
            } else {
                reason = "the cover isn't saved to the shared folder \(group) yet"
            }
            report = "\(snapshot.videoId)|none|\(reason)"
            line = "no cover in the update: \(reason)"
        }
        guard report != lastCoverReport else { return }
        lastCoverReport = report
        TrackLog.d("LiveActivity", line, about: snapshot.videoId)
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

        let verifiedArtwork: String? = hasVerifiedArtwork ? snapshot.artworkFileName : nil
        reportCover(of: snapshot, sending: verifiedArtwork)
        if artworkJustSaved || (verifiedArtwork != nil && snapshot.artworkURL != lastArtworkURL) {
            artworkRevision &+= 1
            lastArtworkURL = snapshot.artworkURL
        } else if verifiedArtwork == nil {
            lastArtworkURL = nil
        }

        let candidate = PlaybackLiveActivityAttributes.ContentState(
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

        if let previous = lastPushedState, !shouldPush(next: candidate, over: previous), alreadyActive {
            return
        }
        schedule(.active(candidate))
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
            || next.qualityLabel != previous.qualityLabel {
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
            logUpdate(state, over: lastPushedState, starting: false)
            await activity.update(content)
            lastPushedState = state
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
            + (state.qualityLabel.map { ", \($0)" } ?? ""), about: state.videoId)
    }

    @available(iOS 17.0, *)
    private func staleDeadline(for state: PlaybackLiveActivityAttributes.ContentState) -> Date? {
        if state.isPlaying, state.durationMs > 0 {
            let remaining = max(0, Double(state.durationMs - state.positionMs) / 1_000)
            return state.updatedAt.addingTimeInterval(max(60, remaining + 30))
        }
        return nil
    }
    #endif
}
