// Liquid Glass Best Part skip pill anchored over player artwork.
import AVFoundation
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
                            smartFadeEnabled: settings.smartFadeEnabled,
                            inParty: model.party.inParty,
                            song: song
                        ),
                        onTap: { model.sheet = .pipeline }
                    )
                }
            }
            .frame(width: rect.width, height: rect.height, alignment: .bottom)
            .scaleEffect(pose.scale)
            .offset(pose.offset)
            .position(x: rect.midX, y: rect.midY)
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
    /// The Hi-Res check's short verdict for this song, once it has run.
    @State private var hiResVerdict: (song: String, text: String)?
    @Environment(PlayerController.self) private var player

    private var shown: String? {
        guard let line else { return nil }
        guard let verdict = hiResVerdict, verdict.song == song.videoId else { return line }
        return "\(line) · \(verdict.text)"
    }

    var body: some View {
        Button(action: onTap) {
            Text(shown ?? "Reading audio…")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(line == nil ? 0.45 : 0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .animation(.easeInOut(duration: 0.25), value: shown)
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
        .task(id: "\(song.videoId)|\(Self.isLossless(line))") { await checkHiRes() }
    }

    /// Verdicts already worked out this session, by song: the player can close and reopen
    /// without the check running again or the verdict vanishing for 12 s.
    @MainActor static var verdicts: [String: String] = [:]

    static func isLossless(_ line: String?) -> Bool {
        guard let line = line?.uppercased() else { return false }
        return line.hasPrefix("FLAC") || line.hasPrefix("ALAC") || line.contains("LOSSLESS")
    }

    /// The Hi-Res check (idea from tcvrf1266-cell's BitChord-iOS fork, which took it from Mornye):
    /// once a lossless song has played 12 s, three 8 s excerpts are decoded and their spectrum read.
    /// A brick-wall cut below 20 kHz means the file was made from an MP3/AAC; a hi-res file with
    /// nothing above the CD band was made from a CD copy. Once per song, logged either way.
    private func checkHiRes() async {
        guard Self.isLossless(line) else { return }
        let id = song.videoId, title = song.title
        if let known = Self.verdicts[id] {
            hiResVerdict = (id, known)
            return
        }
        try? await Task.sleep(for: .seconds(12))
        // A stream is read only once it is whole on the phone (see `currentAssetForAnalysis`):
        // checked every 10 s while the song plays.
        var target: (itemID: String, asset: AVURLAsset)?
        var waited = false
        while !Task.isCancelled, target == nil {
            switch await player.engine.currentAssetForAnalysis() {
            case .success(let found):
                target = found
            case .failure(.streamStillLoading):
                if !waited {
                    TrackLog.d("Player", "Hi-Res check '\(title)': waiting until the whole song is on the phone", about: id)
                    waited = true
                }
                try? await Task.sleep(for: .seconds(10))
            case .failure(.nothing):
                TrackLog.d("Player", "Hi-Res check '\(title)': skipped (nothing readable is playing, e.g. a streamed playlist)", about: id)
                return
            }
        }
        guard !Task.isCancelled, let target else { return }
        let itemID = target.itemID, asset = target.asset
        TrackLog.d("Player", "Hi-Res check '\(title)': reading three 8 s excerpts", about: id)
        let started = Date()
        do {
            let verdict = try await Task.detached(priority: .utility) { try await SpectralCheck.run(asset: asset) }.value
            guard !Task.isCancelled, player.engine.currentItem?.id == itemID else { return }
            let khz = String(format: "%.1f", verdict.ceilingHz / 1_000)
            let rate = String(format: "%.1f", verdict.sampleRate / 1_000)
            let short: String?
            let why: String
            switch verdict.kind {
            case .fullBand:
                short = verdict.sampleRate > 50_000 ? "True hi-res" : "Full band"
                why = "real lossless: sound reaches \(khz) kHz of a \(rate) kHz file"
            case .lossyOrigin:
                short = "Maybe from MP3/AAC"
                why = "sound stops dead at \(khz) kHz, the cut an MP3/AAC encoder leaves"
            case .upsampledFromCD:
                short = "CD upscaled"
                why = "a \(rate) kHz file with nothing above the CD band (\(khz) kHz)"
            case .inconclusive:
                short = nil
                why = "inconclusive (too quiet, short or unusual to tell)"
            }
            TrackLog.i("Player", String(format: "Hi-Res check '%@': %@ (%.1f s)", title, why, Date().timeIntervalSince(started)), about: id)
            if let short {
                hiResVerdict = (id, short)
                Self.verdicts[id] = short
            }
        } catch is CancellationError {
            return
        } catch {
            TrackLog.w("Player", "Hi-Res check '\(title)': could not read the audio (\(error.localizedDescription))", about: id)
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
                if reduceBlur {
                    Capsule().fill(Color.black.opacity(0.76))
                } else if #available(iOS 26.0, *) {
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
