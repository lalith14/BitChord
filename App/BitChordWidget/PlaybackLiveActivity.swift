// Dynamic Island and Lock Screen Live Activity UI for BitChord playback using shared App Group cover art and AppIntents.

#if canImport(ActivityKit)
import ActivityKit
import AppIntents
import SwiftUI
import UIKit
import WidgetKit

/// The Live Activity.
///
/// The card takes its colour from the cover (a darkened shade of the cover's second colour behind,
/// its main colour, lifted until it reads on black, for the bar and the time left). The times run
/// on the phone's own clock (`Text(timerInterval:)`) from the moment of the app's last update, so
/// they keep time between updates instead of standing still until the next one; only while audio is
/// actually playing (``WidgetFace/timerInterval``), so loading or paused shows a still time. The bar
/// is drawn by hand from that update: Apple's self-running bar (`ProgressView(timerInterval:)`) has
/// crashed in this app's widgets (see `LockProgressTrack`).
@available(iOS 17.0, *)
struct PlaybackLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PlaybackLiveActivityAttributes.self) { context in
            let state = context.state
            let art = liveArt(for: state)
            let palette = LivePalette(art: art)
            Group {
                if context.isStale {
                    SongOverLockScreenView()
                } else {
                    PlaybackLockScreenLiveActivityView(state: state, art: art, palette: palette)
                }
            }
                .widgetURL(SharedConstants.openPlayerURL)
                // iOS's own player card on the Lock Screen: grey glass over the wallpaper, not a
                // solid colour. A see-through tint lets iOS's blur show through.
                .activityBackgroundTint(Color(white: 0.16).opacity(0.55))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let snapshot = state.asSnapshot()
            let face = WidgetFace(snapshot, at: state.updatedAt)
            // The song sent last has ended and iOS took no newer one (``SongOverLabels``).
            let isOver = context.isStale
            let art = isOver ? nil : liveArt(for: state)
            let palette = LivePalette(art: art)
            let subtitle = liveSubtitle(for: face)

            return DynamicIsland {
                // iOS's own opened player, measured from screenshots: a 62-point cover, song and
                // artist both at 17, the sound-wave mark top right, a thick bar and big buttons.
                DynamicIslandExpandedRegion(.leading) {
                    LiveActivityArtworkView(art: art, revision: state.artworkRevision, size: 56, corner: 11)
                        .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    LiveActivityWaveMark(quality: isOver ? nil : state.qualityLabel.map(shortQuality), tint: palette.accent)
                        .padding(.trailing, 4)
                }

                DynamicIslandExpandedRegion(.center) {
                    Group {
                        if isOver {
                            SongOverLabels()
                        } else {
                            LiveActivityTrackLabels(
                                face: face,
                                subtitle: subtitle,
                                alignment: .leading,
                                titleSize: 17,
                                subtitleOpacity: 0.6,
                                subtitleSize: 16
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Kept within about 160 points: the opened island cuts off what is below that.
                DynamicIslandExpandedRegion(.bottom) {
                    if !isOver {
                        VStack(spacing: 2) {
                            LiveActivityProgressRow(face: face, tint: palette.accent, track: .white.opacity(0.22),
                                                    secondary: .white.opacity(0.62), fontSize: 12, barHeight: 5)
                            LiveActivityTransportRow(face: face, likeTint: palette.accent, large: true)
                        }
                        .padding(.horizontal, 4)
                    }
                }
            } compactLeading: {
                LiveActivityArtworkView(art: art, revision: state.artworkRevision, size: 24, corner: 7)
            } compactTrailing: {
                if isOver {
                    Image(systemName: "waveform")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .accessibilityLabel(SharedStrings.widgetOpenBitChord)
                } else {
                    LiveActivityCompactStatus(face: face, tint: palette.accent)
                }
            } minimal: {
                LiveActivityArtworkView(art: art, revision: state.artworkRevision, size: 22, corner: 6)
            }
            // Less room lost above and below: the opened island stops at about 160 points.
            .contentMargins(.top, 10, for: .expanded)
            .contentMargins(.bottom, 8, for: .expanded)
            .widgetURL(SharedConstants.openPlayerURL)
            .keylineTint(palette.accent.opacity(0.5))
        }
    }
}

/// The cover: the file in the shared App Group folder when the app could save it there, otherwise
/// the small copy carried in the update (``PlaybackLiveActivityAttributes/ContentState/thumbnail``).
@available(iOS 17.0, *)
private func liveArt(for state: PlaybackLiveActivityAttributes.ContentState) -> WidgetArt? {
    if let art = WidgetArt.loadCompact(for: state.asSnapshot()) { return art }
    guard let data = state.thumbnail, let image = UIImage(data: data) else { return nil }
    return WidgetArt.makeCompact(from: image, maxPixels: 192)
}

// MARK: - Colours

/// The Live Activity's colours, from the cover: `card` dark enough for white text on any cover,
/// `accent` light enough to read on black and on the card. No cover yet: the app's plum and white.
private struct LivePalette {
    let accent: Color
    let card: Color

    init(art: WidgetArt?) {
        guard let art else {
            accent = .white
            card = Color(red: 0.16, green: 0.13, blue: 0.19)
            return
        }
        // Lifted towards white until it is about as bright as a mid grey or more.
        let luminance = 0.2126 * art.accentRed + 0.7152 * art.accentGreen + 0.0722 * art.accentBlue
        let lift = luminance < 0.55 ? (0.55 - luminance) / max(1 - luminance, 0.01) : 0
        func lifted(_ value: Double) -> Double { min(1, value + (1 - value) * lift) }
        accent = Color(red: lifted(art.accentRed), green: lifted(art.accentGreen), blue: lifted(art.accentBlue))
        // Darkened to at most 42 %: white text on it stays well above 4.5:1.
        card = Color(red: art.secondaryRed * 0.42, green: art.secondaryGreen * 0.42, blue: art.secondaryBlue * 0.42)
    }
}

// MARK: - Lock Screen Banner

/// Laid out like iOS's own Now Playing card: the cover with the song beside it, then the time, the
/// bar and the time left on one line, then the controls. About 135 points tall: iOS cuts a Lock
/// Screen Live Activity off at about 160, which took the controls off the first redesign.
@available(iOS 17.0, *)
private struct PlaybackLockScreenLiveActivityView: View {
    let state: PlaybackLiveActivityAttributes.ContentState
    let art: WidgetArt?
    let palette: LivePalette

    var body: some View {
        let face = WidgetFace(state.asSnapshot(), at: state.updatedAt)

        // The same layout as the opened island, on iOS's grey glass.
        VStack(spacing: 8) {
            HStack(alignment: .center, spacing: 14) {
                LiveActivityArtworkView(art: art, revision: state.artworkRevision, size: 56, corner: 11)

                LiveActivityTrackLabels(
                    face: face,
                    subtitle: liveSubtitle(for: face),
                    alignment: .leading,
                    titleSize: 17,
                    subtitleOpacity: 0.62,
                    subtitleSize: 16
                )
                .frame(maxWidth: .infinity, alignment: .leading)

                LiveActivityWaveMark(quality: state.qualityLabel.map(shortQuality), tint: palette.accent)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .fixedSize(horizontal: false, vertical: true)

            LiveActivityProgressRow(face: face, tint: palette.accent, track: .white.opacity(0.22),
                                    secondary: .white.opacity(0.72), fontSize: 12, barHeight: 5)

            LiveActivityTransportRow(face: face, likeTint: palette.accent, large: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

/// Once the song it shows has ended: iOS refuses a newer one while the app plays in the background,
/// so rather than name the wrong song the activity says whose it is. Tapping it opens the player, as
/// always. No controls: whether it still plays isn't known here, and iOS's own player has them.
@available(iOS 17.0, *)
private struct SongOverLabels: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "BitChord")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
            Text("Tap to open the player")
                .font(.system(size: 16))
                .foregroundStyle(.white.opacity(0.62))
        }
        .lineLimit(1)
    }
}

@available(iOS 17.0, *)
private struct SongOverLockScreenView: View {
    var body: some View {
        HStack(spacing: 14) {
            LiveActivityArtworkView(art: nil, revision: 0, size: 44, corner: 10)
            SongOverLabels()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// MARK: - Shared Live Activity Subviews

@available(iOS 17.0, *)
private struct LiveActivityArtworkView: View {
    let art: WidgetArt?
    let revision: Int
    let size: CGFloat
    let corner: CGFloat

    var body: some View {
        Group {
            if let art {
                Image(uiImage: art.cover)
                    .resizable()
                    .scaledToFill()
                    .id(revision)
            } else {
                ZStack {
                    LinearGradient(
                        colors: [WidgetPalette.crimson.opacity(0.85), Color(red: 0.45, green: 0.08, blue: 0.16)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "music.note")
                        .font(.system(size: max(10, size * 0.42), weight: .bold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(.white.opacity(0.16), lineWidth: 0.7)
        }
        .accessibilityLabel(SharedStrings.widgetArtwork)
    }
}

/// A small tag: the stream's quality, or where it plays.
@available(iOS 17.0, *)
private struct LiveQualityTag: View {
    let label: String
    let tint: Color
    let filled: Bool

    var body: some View {
        Text(label)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background {
                if filled {
                    Capsule().fill(.white.opacity(0.12))
                } else {
                    Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.8)
                }
            }
            .fixedSize()
    }
}

/// The small island's right side: a ring that empties as the song plays, in the cover's colour,
/// as Spotify and Apple Music show it. While audio plays it is Apple's self-running ring
/// (`ProgressView(timerInterval:)` drawn circular), which iOS moves on the phone's clock between
/// the app's updates; paused, it is drawn by hand at where the song stopped. The straight
/// self-running bar crashed in this app's Home Screen widgets (`LockProgressTrack`); the ring is
/// a different style, and the Live Activity is not drawn by those widgets' renderer.
@available(iOS 17.0, *)
private struct LiveActivityCompactStatus: View {
    let face: WidgetFace
    let tint: Color

    var body: some View {
        Group {
            if let interval = face.timerInterval {
                ProgressView(timerInterval: interval, countsDown: true) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .progressViewStyle(.circular)
                .tint(tint)
                .frame(width: 20, height: 20)
            } else {
                switch face.statusKind {
                case .loading:
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.75))
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.orange)
                default:
                    LiveActivityStillRing(left: 1 - min(max(face.progress, 0), 1), tint: tint)
                }
            }
        }
        .frame(minWidth: 22, minHeight: 22)
        .accessibilityLabel(face.toggleLabel)
    }
}

/// The ring while nothing plays: what was left of the song when it stopped, with a pause mark.
private struct LiveActivityStillRing: View {
    let left: Double
    let tint: Color

    var body: some View {
        ZStack {
            Circle()
                .stroke(tint.opacity(0.25), lineWidth: 3)
            Circle()
                .trim(from: 0, to: left)
                .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: "pause.fill")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(tint)
        }
        .frame(width: 18, height: 18)
    }
}

/// One line, as in iOS's player: the time played, the bar, the time left. The times tick on the
/// phone's clock while audio plays, and each has a fixed width (a ticking time reserves room for
/// its widest reading and would otherwise stretch the line). The minus is part of the same text as
/// the time left, so it sits against it: on its own beside a fixed-width time it stood apart, as in
/// "−   3:16".
@available(iOS 17.0, *)
private struct LiveActivityProgressRow: View {
    let face: WidgetFace
    let tint: Color
    let track: Color
    let secondary: Color
    var fontSize: CGFloat = 11
    var barHeight: CGFloat = 5

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let interval = face.timerInterval {
                    Text(timerInterval: interval, countsDown: false)
                } else {
                    Text(face.elapsedText)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(width: timeWidth(face, fontSize: fontSize), alignment: .leading)

            LiveActivityProgressBar(progress: face.progress, tint: tint, track: track, height: barHeight)

            Group {
                if let interval = face.timerInterval {
                    Text(verbatim: "−") + Text(timerInterval: interval, countsDown: true)
                } else {
                    Text(verbatim: "−" + face.remainingText)
                }
            }
            .multilineTextAlignment(.trailing)
            .frame(width: timeWidth(face, fontSize: fontSize) + 6, alignment: .trailing)
        }
        .font(.system(size: fontSize, weight: .medium, design: .rounded))
        .monospacedDigit()
        .foregroundStyle(secondary)
        .lineLimit(1)
    }
}

/// Room for the longest time this song can show at `fontSize`: "3:45", "12:34", or "1:23:45" past
/// an hour. Too narrow, a ticking time is cut short ("1…").
private func timeWidth(_ face: WidgetFace, fontSize: CGFloat) -> CGFloat {
    let characters = CGFloat(max(4, face.durationText.count))
    return (characters * 0.62 + 0.4) * fontSize
}

/// Crash-free Capsule progress bar backed by SwiftUI Layout instead of GeometryReader or ProgressView(timerInterval:).
@available(iOS 17.0, *)
private struct LiveActivityProgressBar: View {
    let progress: Double
    let tint: Color
    let track: Color
    let height: CGFloat

    var body: some View {
        let clamped = progress.isFinite ? min(1, max(0, progress)) : 0
        ZStack(alignment: .leading) {
            Capsule()
                .fill(track)
            if clamped > 0 {
                LiveActivityFillLayout(fraction: clamped, height: height) {
                    Capsule()
                        .fill(tint)
                }
            }
        }
        .frame(height: height)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}

@available(iOS 17.0, *)
private struct LiveActivityFillLayout: Layout {
    let fraction: Double
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = (proposal.width ?? 0).isFinite ? max(0, proposal.width ?? 0) : 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0,
              let subview = subviews.first else { return }
        let safeFraction = fraction.isFinite ? min(1, max(0, fraction)) : 0
        let fillWidth = safeFraction > 0 ? min(bounds.width, max(bounds.height, bounds.width * safeFraction)) : 0
        subview.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: fillWidth, height: bounds.height)
        )
    }
}

/// Like, previous, play/pause, next and the output, spread across one row as in iOS's player.
/// Each control keeps a 44-point-wide target; the row is 36 points tall.
@available(iOS 17.0, *)
private struct LiveActivityTransportRow: View {
    let face: WidgetFace
    let likeTint: Color
    /// iOS's own player sizes (the opened island and the Lock Screen card): bigger icons, taller row.
    var large = false

    private var rowHeight: CGFloat { large ? 38 : 36 }
    private var skipSize: CGFloat { large ? 24 : 19 }
    private var playSize: CGFloat { large ? 30 : 26 }
    private var sideSize: CGFloat { large ? 19 : 16 }

    var body: some View {
        HStack(spacing: 0) {
            Button(intent: ToggleLikeIntent()) {
                Image(systemName: face.likeSymbol)
                    .font(.system(size: sideSize, weight: .semibold))
                    .foregroundStyle(face.isLiked ? likeTint : .white.opacity(0.75))
                    .frame(width: 44, height: rowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(face.likeLabel)

            Spacer(minLength: 0)

            Button(intent: PreviousTrackIntent()) {
                Image(systemName: "backward.fill")
                    .font(.system(size: skipSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: rowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!face.previousEnabled)
            .opacity(face.opacity(.previous))
            .accessibilityLabel(SharedStrings.widgetPrevious)

            Spacer(minLength: 0)

            Button(intent: TogglePlaybackIntent()) {
                Image(systemName: face.toggleSymbol)
                    .font(.system(size: playSize, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: rowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(face.toggleLabel)

            Spacer(minLength: 0)

            Button(intent: NextTrackIntent()) {
                Image(systemName: "forward.fill")
                    .font(.system(size: skipSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: rowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!face.nextEnabled)
            .opacity(face.opacity(.next))
            .accessibilityLabel(SharedStrings.widgetNext)

            Spacer(minLength: 0)

            Image(systemName: outputSymbol(for: face.outputLabel))
                .font(.system(size: sideSize - 1, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 44, height: rowHeight)
                .accessibilityLabel(face.outputLabel)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct LiveActivityTrackLabels: View {
    let face: WidgetFace
    let subtitle: String?
    let alignment: HorizontalAlignment
    let titleSize: CGFloat
    let subtitleOpacity: Double
    var subtitleSize: CGFloat = 13

    var body: some View {
        VStack(alignment: alignment, spacing: 2) {
            HStack(spacing: 4) {
                Text(face.title)
                    .font(.system(size: titleSize, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if face.isExplicit {
                    Image(systemName: face.explicitSymbol)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.78))
                        .fixedSize()
                        .accessibilityLabel("Explicit")
                }
            }
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: subtitleSize))
                    .foregroundStyle(face.statusKind == .failed ? Color.orange : .white.opacity(subtitleOpacity))
                    .lineLimit(1)
            }
        }
    }
}

private func liveSubtitle(for face: WidgetFace) -> String? {
    switch face.statusKind {
    case .failed:
        return face.statusDetail ?? face.artist
    case .loading:
        if let detail = face.statusDetail {
            return face.artist.map { "\($0) · \(detail)" } ?? detail
        }
        return face.artist
    default:
        return face.artist
    }
}

/// iOS's sound-wave mark at the top right of its player, in the cover's colour, with the stream's
/// quality ("Hi-Res", "Lossless") small beneath it. Still: a Live Activity can't animate on its own.
@available(iOS 17.0, *)
private struct LiveActivityWaveMark: View {
    let quality: String?
    let tint: Color

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Image(systemName: "waveform")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            if let quality {
                Text(quality)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint.opacity(0.85))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}

/// The island's tag, short: "Hi-Res", "Lossless", "Atmos".
private func shortQuality(_ label: String) -> String {
    switch label {
    case "Hi-Res Lossless": return "Hi-Res"
    case "Dolby Atmos": return "Atmos"
    default: return label
    }
}

private func outputSymbol(for outputName: String) -> String {
    let lower = outputName.lowercased()
    if lower.contains("airpod") { return "airpods.gen3" }
    if lower.contains("airplay") { return "airplayaudio" }
    if lower.contains("usb") || lower.contains("dac") || lower.contains("hdmi") { return "cable.connector" }
    if lower.contains("headphone") || lower.contains("car") || lower.contains("bluetooth") { return "headphones" }
    // The phone's own speaker: iOS's player shows its AirPlay mark there.
    if lower.contains("speaker") || lower.contains("iphone") { return "airplayaudio" }
    return "hifispeaker.fill"
}
#endif
