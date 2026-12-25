import BitChordCore
import SwiftUI
import UIKit

// Ports the song row of ui/components/Common.kt (SongRow, ExplicitSongTitle) and the swipe-to-
// queue plumbing MainActivity.kt gave every list.

/// Resolve once in the displayed order. A playlist slot only has meaning within its video ID.
enum PlayingMatch {
    static func index<Row>(in rows: [Row], current: Song?, preferredIndex: Int? = nil,
                           song: (Row) -> Song?) -> Int? {
        guard let current else { return nil }
        var firstID: Int?
        var byName: Int?
        var preferred: Int?
        var slot: Int?
        for (index, row) in rows.enumerated() {
            guard let candidate = song(row) else { continue }
            if let entry = current.queueEntryId, candidate.queueEntryId == entry { return index }
            if !current.videoId.isEmpty, candidate.videoId == current.videoId {
                if firstID == nil { firstID = index }
                if index == preferredIndex { preferred = index }
                if slot == nil, let id = current.setVideoId, !id.isEmpty, candidate.setVideoId == id {
                    slot = index
                }
            } else if firstID == nil, byName == nil, candidate.isSameTrackAs(current) {
                byName = index
            }
        }
        return slot ?? preferred ?? firstID ?? byName
    }

    static func index(in songs: [Song], current: Song?, preferredIndex: Int? = nil) -> Int? {
        index(in: songs, current: current, preferredIndex: preferredIndex) { $0 }
    }

    /// A playlist may be returned as either a raw ID or a VL-prefixed browse ID.
    static func isParent(_ id: String?, of current: Song?) -> Bool {
        guard let id, !id.isEmpty, let current, BrowseType.of(browseId: id) != .artist else { return false }
        func canonical(_ value: String) -> Substring {
            value.hasPrefix("VL") ? value.dropFirst(2) : value[...]
        }
        if let album = current.albumId, canonical(album) == canonical(id) { return true }
        guard current.playbackSourceType == .browse, let source = current.playbackSourceId else { return false }
        return canonical(source) == canonical(id)
    }

    static func shelf(_ items: [ShelfItem], current: Song?) -> Set<Int> {
        guard let current else { return [] }
        var matches = Set<Int>()
        var parents = Set<String>()
        if let track = index(in: items, current: current, song: { $0.shelfSong }) {
            matches.insert(track)
        }
        for (index, item) in items.enumerated() {
            if let id = item.browseId, item.videoId?.isEmpty != false, isParent(id, of: current), parents.insert(id).inserted {
                matches.insert(index)
            }
        }
        return matches
    }
}

/// Android's SearchPlayingBars. Only the 13 × 14 drawing updates on each frame.
struct PlayingBars: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppRouter.self) private var router
    @State private var started = Date()
    @State private var suspendedAt: Date?

    var body: some View {
        let still = reduceMotion || settings.reduceAnimation || scenePhase != .active || router.nowPlaying.isPresented
        let origin = started
        let frozen = suspendedAt
        // 20 frames a second is plenty for three bars this small.
        TimelineView(.animation(minimumInterval: 0.05, paused: still)) { context in
            let ms = max(0, Int((frozen ?? context.date).timeIntervalSince(origin) * 1_000))
            SwiftUI.Canvas { canvas, size in
                for (index, minimum) in [0.38, 0.78, 0.52].enumerated() {
                    let duration = 520 + index * 130
                    let peak = 260 + index * 50
                    let time = ms % (duration * 2)
                    let t = min(time, duration * 2 - time)
                    let progress = t <= peak ? Double(t) / Double(peak) : Double(duration - t) / Double(duration - peak)
                    let height = size.height * (minimum + (1 - minimum) * progress)
                    let rect = CGRect(x: CGFloat(index * 5), y: size.height - height, width: 3, height: height)
                    canvas.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(.white))
                }
            }
        }
        .onChange(of: still, initial: true) { _, paused in
            if paused {
                suspendedAt = Date()
            } else if let frozen = suspendedAt {
                started.addTimeInterval(Date().timeIntervalSince(frozen))
                suspendedAt = nil
            }
        }
        .frame(width: 13, height: 14)
        .frame(width: 24, height: 24)
        .background(.black.opacity(0.52), in: RoundedRectangle(cornerRadius: 6, style: .circular))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct PlayingArtworkOverlay: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        if player.isPlaying { PlayingBars() }
    }
}

extension View {
    func playingOverlay(_ isCurrent: Bool) -> some View {
        overlay {
            if isCurrent { PlayingArtworkOverlay() }
        }
    }
}

/// One track in a list: artwork (or a track number), title with the explicit badge, artist, and a
/// More button. Long-press opens the song actions sheet; a horizontal swipe queues the track (play
/// next or add to queue, per the setting); the playing track is highlighted.
struct SongRow: View {
    let song: Song
    let isCurrent: Bool
    /// Shown instead of the artwork on album pages (the track number).
    var number: Int?
    /// Replaces the artist line (e.g. "Song • Artist • 3:20" on search results).
    var subtitle: String?
    /// Whether the swipe queues the row. Off on the queue panel itself.
    var swipeToQueue = true
    /// Shows `song.sourceQuality` inline ahead of the subtitle (Addon search rows).
    var showSourceQuality = false
    /// Dims rows blocked by the active Wi-Fi/cellular audio quality ceiling.
    var isBlocked = false
    /// Optional swipe override (blocked addon rows explain the quality block instead of queueing).
    var onSwipeToQueue: (() -> Void)? = nil
    let onTap: () -> Void

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router

    var body: some View {
        let subtitleText = subtitle ?? song.artist
        HStack(spacing: 12) {
            leading(isCurrent: isCurrent)
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: song, font: AppTheme.Typeface.title, color: isCurrent ? .accentColor : .primary)
                subtitleRow(subtitleText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let duration = song.durationText, !duration.isEmpty, subtitle == nil {
                Text(duration)
                    .font(AppTheme.Typeface.bodySmall.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            MenuAnchorButton(showsPreviewCard: false) {
                Haptics.shared.play(.tap)
                router.present(.songActions(song))
            } label: {
                Image(systemName: AppSymbol.more)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.more)
        }
        .padding(.horizontal, AppTheme.gutter)
        .padding(.vertical, 6)
        .opacity(isBlocked ? 0.42 : 1)
        .heldContextTrigger(showsPreviewCard: true, squeezeScale: 0.97, onTap: onTap) {
            Haptics.shared.play(.tap)
            router.present(.songActions(song))
        }
        .modifier(SwipeToQueue(enabled: swipeToQueue && player.settings.swipeSongsToQueue, playNext: player.settings.swipeToPlayNext) {
            if let onSwipeToQueue {
                onSwipeToQueue()
            } else {
                player.queueFromSwipe(song)
            }
        })
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("songRow")
        .accessibilityValue(isCurrent ? L10n.nowPlaying : "")
        .accessibilityAction(named: Text(player.settings.swipeToPlayNext ? L10n.playNext : L10n.addToQueue)) {
            player.queueFromSwipe(song)
        }
    }

    @ViewBuilder
    private func subtitleRow(_ text: String) -> some View {
        let quality = showSourceQuality ? SourceQualityBadgeInfo(quality: song.sourceQuality) : nil
        HStack(spacing: 4) {
            if let quality {
                Image(systemName: quality.symbol)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(quality.label)
                    .font(AppTheme.Typeface.bodySmall)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                if !text.isEmpty {
                    Text("·")
                        .font(AppTheme.Typeface.bodySmall)
                        .foregroundStyle(.secondary)
                }
            }
            Text(text)
                .font(AppTheme.Typeface.bodySmall)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func leading(isCurrent: Bool) -> some View {
        if let number {
            ZStack {
                if isCurrent && player.isPlaying {
                    PlayingBars()
                } else {
                    Text("\(number)")
                        .font(AppTheme.Typeface.bodySmall.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 28)
        } else {
            ArtworkImage(song: song, pixels: ArtworkSize.row)
                .trackThumbnailFrame(isVideo: song.isVideo, height: 48)
                .playingOverlay(isCurrent)
        }
    }
}

private struct SourceQualityBadgeInfo {
    let symbol: String
    let label: String

    init?(quality: SourceQuality?) {
        switch quality {
        case .dolby:
            symbol = "dot.radiowaves.left.and.right"
            label = "Dolby Atmos"
        case .hiRes:
            symbol = "waveform"
            label = L10n.hiResLossless
        case .lossless:
            symbol = "waveform"
            label = L10n.lossless
        case .high:
            symbol = "headphones"
            label = L10n.highQuality
        case .low, nil:
            return nil
        }
    }
}

/// A title with YouTube Music's "E" badge when the track is explicit (Common.kt's
/// ExplicitSongTitle).
struct ExplicitSongTitle: View {
    let song: Song
    var font: Font = AppTheme.Typeface.title
    var color: Color = .primary

    var body: some View {
        HStack(spacing: 4) {
            Text(song.title)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
            if song.isExplicit == true {
                Image(systemName: AppSymbol.explicit)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Explicit")
            }
        }
    }
}

/// Swipe a row sideways to queue it: the row follows the finger, the queue glyph appears behind it,
/// and letting go past the threshold queues the track (MainActivity's swipe-to-queue). Works in any
/// container, not only a List, and ignores mostly vertical drags so scrolling is untouched.
struct SwipeToQueue: ViewModifier {
    let enabled: Bool
    let playNext: Bool
    let action: () -> Void

    static let threshold: CGFloat = 80
    @State private var offset: CGFloat = 0
    private var armed: Bool { offset >= Self.threshold }
    @GestureState private var dragging = false

    func body(content: Content) -> some View {
        // With the setting off the row carries no drag at all, so nothing on it competes with the
        // list's own scrolling.
        if enabled {
            let row = content
                .offset(x: offset)
                .background(alignment: .leading) {
                    if offset > 4 {
                        Image(systemName: playNext ? AppSymbol.playNext : AppSymbol.addToQueue)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(armed ? Color.accentColor : .secondary)
                            .padding(.leading, AppTheme.gutter)
                            .scaleEffect(armed ? 1.15 : 1)
                    }
                }
            if #available(iOS 18.0, *) {
                row.gesture(QueueSwipePan(changed: update, ended: finish))
            } else {
                row.simultaneousGesture(
                    DragGesture(minimumDistance: 18)
                        .updating($dragging) { _, state, _ in state = true }
                        .onChanged { update($0.translation) }
                        .onEnded { finish($0.translation) }
                )
                .onChange(of: dragging) { _, now in
                    if !now { finish(nil) }
                }
            }
        } else {
            content
        }
    }

    private func update(_ translation: CGSize) {
        let dx = translation.queueSwipeDistance
        if !armed && dx >= Self.threshold { Haptics.shared.play(.tick) }
        offset = min(dx, Self.threshold * 1.4)
    }

    private func finish(_ translation: CGSize?) {
        withAnimation(.spring(duration: 0.3)) { offset = 0 }
        guard let translation, translation.queueSwipeDistance >= Self.threshold else { return }
        Haptics.shared.play(.select)
        action()
    }
}

private extension CGSize {
    var queueSwipeDistance: CGFloat { width > abs(height) * 1.5 ? width : 0 }
}

/// Reject vertical motion before the row can win the scroll view's pan gesture.
/// Checking direction inside a SwiftUI drag callback is too late for a fast flick.
@available(iOS 18.0, *)
private struct QueueSwipePan: UIGestureRecognizerRepresentable {
    let changed: (CGSize) -> Void
    let ended: (CGSize?) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let delta = pan.translation(in: nil)
            return CGSize(width: delta.x, height: delta.y).queueSwipeDistance > 0
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let delta = pan.translation(in: nil)
        let translation = CGSize(width: delta.x, height: delta.y)
        switch pan.state {
        case .began, .changed: changed(translation)
        case .ended: ended(translation)
        case .cancelled, .failed: ended(nil)
        default: break
        }
    }
}
