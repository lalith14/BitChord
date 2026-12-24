// Liquid Glass Best Part skip pill anchored over player artwork.
import BitChordCore
import Playback
import SwiftUI

/// Bottom-center overlay on the player sleeve holding the Best Part pill and optional Nerd Stats.
///
/// With `statsBelow` (the square cover on a phone's player) the stats line leaves the cover for a
/// fixed line just under it, which neither scales with the cover's play/pause pose nor comes and
/// goes while a song loads: "Reading audio…" holds its place until the stream is measured. On the
/// cover it sat over the picture and popped in and out, which looked unsettled.
struct ArtworkFootOverlay: View {
    let song: Song
    let model: NowPlayingModel
    let rect: CGRect
    let pose: ArtworkPose
    let visible: Bool
    var statsBelow = false

    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings

    /// The Color theme always shows the stats line, as the owner asked: the quality is part of the
    /// look there, not a debug extra.
    private var showsStats: Bool {
        settings.showNerdStats || settings.playerTheme == .coverColor
    }

    private var statsLine: String? {
        PlayerNerdStatsText.line(PlayerQuality.snapshot(player: player))
    }

    var body: some View {
        if visible {
            ZStack {
                onCover
                if statsBelow && showsStats {
                    PlayerStatsLineBelow(song: song, line: statsLine) { model.sheet = .pipeline }
                        .frame(width: rect.width + 40, height: PlayerStatsLineBelow.height)
                        .position(x: rect.midX, y: rect.maxY + 2 + PlayerStatsLineBelow.height / 2)
                }
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private var onCover: some View {
        let statsOnCover = showsStats && !statsBelow
        if settings.showBestPart || statsOnCover {
            VStack(spacing: 4) {
                if settings.showBestPart {
                    BestPartPill(song: song, model: model)
                        .padding(.bottom, statsOnCover ? 0 : 12)
                }
                if statsOnCover {
                    PlayerNerdStatsOverlay(
                        statsLine: statsLine,
                        automixLine: PlayerNerdStatsText.automixLine(
                            smartFadeEnabled: settings.effectiveAutomix,
                            inParty: model.party.inParty,
                            song: song
                        ),
                        onTap: { model.sheet = .pipeline }
                    )
                }
            }
            .frame(width: rect.width, height: rect.height, alignment: .bottom)
            .scaleEffect(pose.scale)
            .modifier(ArtworkPosition(x: rect.midX, y: rect.midY, offset: pose.offset))
            .dockStats()
        }
    }
}

/// The stats line in its own fixed place under the cover. Logs, once per song, what it showed and
/// how long after the song came up the measured figures replaced "Reading audio…".
struct PlayerStatsLineBelow: View {
    static let height: CGFloat = 16

    let song: Song
    let line: String?
    let onTap: () -> Void

    @State private var shownSince = Date()
    @State private var loggedFor: String?

    var body: some View {
        Button(action: onTap) {
            Text(line ?? "Reading audio…")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(line == nil ? 0.45 : 0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .animation(.easeInOut(duration: 0.25), value: line)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("nowPlaying.nerdStats")
        .accessibilityHint("Shows the full audio details")
        .onChange(of: song.videoId, initial: true) { _, _ in shownSince = Date() }
        .onChange(of: line, initial: true) { _, now in
            guard let now, loggedFor != song.videoId else { return }
            loggedFor = song.videoId
            let wait = Date().timeIntervalSince(shownSince)
            TrackLog.d("Player", String(format: "stats line under the cover for '%@': %@ (measured %.1f s after the song came up)",
                                        song.title, now, wait), about: song.videoId)
        }
    }
}

/// Interactive Liquid Glass pill that jumps directly to a song's most replayed section or chorus.
struct BestPartPill: View {
    let song: Song
    let model: NowPlayingModel

    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isAhead = false

    private static let aheadSlackMs: Int64 = 400
    private static let heardWindowMs: Int64 = 20_000

    private var currentBestPartMs: Int64? {
        model.bestPartStartMs(for: song)
    }

    private var songKey: String {
        "\(song.id)|\(song.videoId)"
    }

    private var isVisible: Bool {
        settings.showBestPart
            && currentBestPartMs != nil
            && isAhead
            && !model.isBestPartHeard(for: song)
            && !player.isTransitioning
            && !player.controlsLocked
    }

    private var reduceAnimation: Bool {
        reduceMotion || settings.reduceAnimation
    }

    var body: some View {
        let targetMs = currentBestPartMs
        ZStack {
            if isVisible {
                Button(action: jumpToBestPart) {
                    pillLabel
                        .padding(.leading, 13)
                        .padding(.trailing, 11)
                        .padding(.vertical, 7)
                        .frame(minHeight: 34)
                        .modifier(BestPartGlassModifier(reduceBlur: settings.reduceDynamicBlur))
                }
                .buttonStyle(BestPartPressStyle(reduceMotion: reduceAnimation))
                .accessibilityLabel("Skip to the best part")
                .accessibilityValue(formattedTimestamp ?? "")
                .accessibilityIdentifier("nowPlaying.bestPart")
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            } else {
                Color.clear
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            }
        }
        .background {
            // Isolate the 4 Hz position reads here so Liquid Glass only re-evaluates on threshold crossings.
            BestPartPositionProbe(
                player: player,
                targetMs: targetMs,
                aheadSlackMs: Self.aheadSlackMs,
                heardWindowMs: Self.heardWindowMs,
                isAhead: $isAhead,
                onReach: { model.markBestPartHeard(for: song) }
            )
            .id(songKey)
        }
        .animation(reduceAnimation ? nil : .easeInOut(duration: 0.25), value: isVisible)
    }

    private var formattedTimestamp: String? {
        guard let targetMs = currentBestPartMs else { return nil }
        return PlayerTime.format(TimeInterval(targetMs) / 1_000)
    }

    private var pillLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: AppSymbol.musicNote)
                .font(.system(size: 12.5, weight: .bold))
            Text("Best Part")
                .font(.footnote.weight(.semibold))
            if let formattedTimestamp {
                Text("·")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.white.opacity(0.55))
                Text(formattedTimestamp)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.88))
            }
            Image(systemName: "chevron.forward")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.white.opacity(0.72))
        }
        .foregroundStyle(.white)
        .lineLimit(1)
        .shadow(color: .black.opacity(0.32), radius: 1.5, y: 0.5)
    }

    private func jumpToBestPart() {
        guard let targetMs = currentBestPartMs else { return }
        Haptics.shared.play(.tap)
        model.markBestPartHeard(for: song)
        player.seek(to: TimeInterval(targetMs) / 1_000)
    }
}

private struct BestPartPositionProbe: View {
    let player: PlayerController
    let targetMs: Int64?
    let aheadSlackMs: Int64
    let heardWindowMs: Int64
    @Binding var isAhead: Bool
    let onReach: () -> Void

    var body: some View {
        let positionMs = Int64(player.position * 1_000)
        let ahead = targetMs.map { positionMs < $0 - aheadSlackMs } ?? false
        let reaching = targetMs.map { positionMs >= $0 - aheadSlackMs && positionMs <= $0 + heardWindowMs } ?? false
        Color.clear
            .onChange(of: ahead, initial: true) { _, value in
                if isAhead != value { isAhead = value }
            }
            .onChange(of: reaching, initial: true) { _, value in
                if value { onReach() }
            }
            .accessibilityHidden(true)
    }
}

/// Applies optical Liquid Glass on iOS 26+ or a balanced translucent frost fallback.
private struct BestPartGlassModifier: ViewModifier {
    var glass = GlassAppearance()
    let reduceBlur: Bool

    func body(content: Content) -> some View {
        let rim = LinearGradient(
            colors: [Color.white.opacity(0.46), Color.white.opacity(0.10), Color.white.opacity(0.24)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        let topSmoke: Double = 0.23
        let bottomSmoke: Double = 0.38

        content
            .background {
                if reduceBlur || glass.solid {
                    Capsule().fill(Color.black.opacity(0.76))
                } else if #available(iOS 26.0, *), glass.refracting {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color.black.opacity(bottomSmoke), Color.black.opacity(topSmoke)],
                                startPoint: .bottom,
                                endPoint: .top
                            )
                        )
                        .glassEffect(.clear.tint(Color.black.opacity(0.26)).interactive(), in: Capsule())
                } else {
                    ZStack {
                        Capsule().fill(.ultraThinMaterial)
                        Capsule().fill(Color.black.opacity(0.38))
                    }
                }
            }
            .overlay {
                Capsule()
                    .strokeBorder(rim, lineWidth: 0.85)
            }
            .clipShape(Capsule())
            .shadow(color: .black.opacity(0.26), radius: 10, y: 4)
    }
}

private struct BestPartPressStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .brightness(configuration.isPressed ? 0.06 : 0)
            .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.68), value: configuration.isPressed)
            .contentShape(Capsule())
    }
}
