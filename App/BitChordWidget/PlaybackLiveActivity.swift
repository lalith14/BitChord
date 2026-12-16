// Dynamic Island and Lock Screen Live Activity UI for BitChord playback using shared App Group cover art and AppIntents.

#if canImport(ActivityKit)
import ActivityKit
import AppIntents
import SwiftUI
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
            let art = WidgetArt.loadCompact(for: state.asSnapshot())
            let palette = LivePalette(art: art)
            PlaybackLockScreenLiveActivityView(state: state, art: art, palette: palette)
                .widgetURL(SharedConstants.openPlayerURL)
                .activityBackgroundTint(palette.card)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let snapshot = state.asSnapshot()
            let face = WidgetFace(snapshot, at: state.updatedAt)
            let art = WidgetArt.loadCompact(for: snapshot)
            let palette = LivePalette(art: art)
            let subtitle = liveSubtitle(for: face)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    LiveActivityArtworkView(art: art, revision: state.artworkRevision, size: 56, corner: 14)
                        .padding(.leading, 4)
                        .padding(.top, 2)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    Group {
                        if let tag = state.qualityLabel {
                            LiveQualityTag(label: shortQuality(tag), tint: palette.accent, filled: true)
                        }
                    }
                    .padding(.trailing, 4)
                    .padding(.top, 4)
                }

                DynamicIslandExpandedRegion(.center) {
                    LiveActivityTrackLabels(
                        face: face,
                        subtitle: subtitle,
                        alignment: .leading,
                        titleSize: 16,
                        subtitleOpacity: 0.66
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 10) {
                        LiveActivityProgress(face: face, tint: palette.accent, track: .white.opacity(0.2), secondary: .white.opacity(0.62))
                        LiveActivityTransportRow(face: face, compact: true, flanked: true)
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
                    .padding(.bottom, 2)
                }
            } compactLeading: {
                LiveActivityArtworkView(art: art, revision: state.artworkRevision, size: 24, corner: 7)
            } compactTrailing: {
                LiveActivityCompactStatus(face: face, tint: palette.accent)
            } minimal: {
                LiveActivityArtworkView(art: art, revision: state.artworkRevision, size: 22, corner: 6)
            }
            .widgetURL(SharedConstants.openPlayerURL)
            .keylineTint(palette.accent.opacity(0.5))
        }
    }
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

@available(iOS 17.0, *)
private struct PlaybackLockScreenLiveActivityView: View {
    let state: PlaybackLiveActivityAttributes.ContentState
    let art: WidgetArt?
    let palette: LivePalette

    var body: some View {
        let face = WidgetFace(state.asSnapshot(), at: state.updatedAt)

        VStack(spacing: 12) {
            HStack(spacing: 14) {
                LiveActivityArtworkView(art: art, revision: state.artworkRevision, size: 72, corner: 14)
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 4)

                VStack(alignment: .leading, spacing: 4) {
                    LiveActivityTrackLabels(
                        face: face,
                        subtitle: liveSubtitle(for: face),
                        alignment: .leading,
                        titleSize: 17,
                        subtitleOpacity: 0.72
                    )
                    HStack(spacing: 6) {
                        if let tag = state.qualityLabel {
                            LiveQualityTag(label: tag, tint: palette.accent, filled: false)
                        }
                        LiveQualityTag(label: face.outputLabel, tint: .white.opacity(0.8), filled: false)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(intent: ToggleLikeIntent()) {
                    Image(systemName: face.likeSymbol)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(face.isLiked ? palette.accent : .white.opacity(0.85))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(face.likeLabel)
            }

            LiveActivityProgress(face: face, tint: palette.accent, track: .white.opacity(0.22), secondary: .white.opacity(0.72))

            LiveActivityTransportRow(face: face, compact: false, flanked: false)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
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

/// The small island's right side: the time left, ticking on the phone's clock while it plays;
/// otherwise what the player is doing.
@available(iOS 17.0, *)
private struct LiveActivityCompactStatus: View {
    let face: WidgetFace
    let tint: Color

    var body: some View {
        Group {
            if let interval = face.timerInterval {
                Text(timerInterval: interval, countsDown: true)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .multilineTextAlignment(.trailing)
                    // A timer reserves its widest reading, so it gets a fixed width rather than
                    // stretching the island.
                    .frame(width: timeWidth(face) + 2, alignment: .trailing)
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
                    Image(systemName: face.isPlaying ? "waveform" : "pause.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(face.isPlaying ? tint : .white.opacity(0.68))
                }
            }
        }
        .frame(minWidth: 22, minHeight: 22)
        .accessibilityLabel(face.toggleLabel)
    }
}

/// The bar, with the time played under its left end and the time left under its right.
@available(iOS 17.0, *)
private struct LiveActivityProgress: View {
    let face: WidgetFace
    let tint: Color
    let track: Color
    let secondary: Color

    var body: some View {
        VStack(spacing: 5) {
            LiveActivityProgressBar(progress: face.progress, tint: tint, track: track, height: 6)
            HStack(spacing: 0) {
                Group {
                    if let interval = face.timerInterval {
                        Text(timerInterval: interval, countsDown: false)
                    } else {
                        Text(face.elapsedText)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(width: timeWidth(face), alignment: .leading)

                Spacer(minLength: 0)

                HStack(spacing: 0) {
                    Text("−")
                    Group {
                        if let interval = face.timerInterval {
                            Text(timerInterval: interval, countsDown: true)
                        } else {
                            Text(face.remainingText)
                        }
                    }
                    .multilineTextAlignment(.trailing)
                    .frame(width: timeWidth(face), alignment: .trailing)
                }
            }
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(secondary)
            .lineLimit(1)
        }
    }
}

/// Room for the longest time this song can show: "12:34", or "1:23:45" past an hour.
private func timeWidth(_ face: WidgetFace) -> CGFloat {
    face.durationText.count > 5 ? 50 : 36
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

/// Previous, play/pause, next. In the island, `flanked` adds like and the output either side and
/// sets play/pause in a white circle.
@available(iOS 17.0, *)
private struct LiveActivityTransportRow: View {
    let face: WidgetFace
    let compact: Bool
    let flanked: Bool

    var body: some View {
        HStack(spacing: 0) {
            if flanked {
                Button(intent: ToggleLikeIntent()) {
                    Image(systemName: face.likeSymbol)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(face.isLiked ? 1 : 0.75))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(face.likeLabel)
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
            }

            Button(intent: PreviousTrackIntent()) {
                Image(systemName: "backward.fill")
                    .font(.system(size: compact ? 20 : 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!face.previousEnabled)
            .opacity(face.opacity(.previous))
            .accessibilityLabel(SharedStrings.widgetPrevious)

            Spacer(minLength: 0).frame(maxWidth: flanked ? 18 : 30)

            Button(intent: TogglePlaybackIntent()) {
                Group {
                    if flanked {
                        Image(systemName: face.toggleSymbol)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 46, height: 46)
                            .background(.white, in: Circle())
                    } else {
                        Image(systemName: face.toggleSymbol)
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 48, height: 48)
                    }
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(face.toggleLabel)

            Spacer(minLength: 0).frame(maxWidth: flanked ? 18 : 30)

            Button(intent: NextTrackIntent()) {
                Image(systemName: "forward.fill")
                    .font(.system(size: compact ? 20 : 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!face.nextEnabled)
            .opacity(face.opacity(.next))
            .accessibilityLabel(SharedStrings.widgetNext)

            if flanked {
                Spacer(minLength: 0)
                Image(systemName: outputSymbol(for: face.outputLabel))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 44, height: 44)
                    .accessibilityLabel(face.outputLabel)
            } else {
                Spacer(minLength: 0)
            }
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
                    .font(.system(size: 13))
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
    if lower.contains("speaker") { return "speaker.wave.2.fill" }
    return "hifispeaker.fill"
}
#endif
