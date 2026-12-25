import AVFoundation
import BitChordCore
import MediaPlayer
import PlaybackPolicy
import SwiftUI

// Ports ui/player/PlayerThinSlider.kt (Apple Music's hairline scrubber) and PlayerControls.kt: the
// scrubber with its times and quality badge, the transport, the volume row, the round glyphs, the
// lyrics / output / queue row with its capsules, the output caption, the marquee credits. The
// player is drawn in white alphas over its artwork-coloured backdrop whatever the app's theme, as
// on Android and in Apple Music.

/// Apply additive artwork color only to the foreground, leaving glass and button states intact.
private struct ArtworkInk: ViewModifier {
    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    let darkMenu: Bool

    func body(content: Content) -> some View {
        let blend = settings?.disableBlendEffects == false && !reduceTransparency && contrast != .increased
            && (!darkMenu || scheme == .dark)
        content
            .opacity(blend ? 0.88 : 1)
            .blendMode(blend ? .plusLighter : .normal)
    }
}

extension View {
    func artworkInk(darkMenu: Bool = false) -> some View {
        modifier(ArtworkInk(darkMenu: darkMenu))
    }
}

// MARK: - Thin slider

/// A hairline capsule with no thumb that thickens under the finger and settles back on release.
/// One gesture takes taps and drags alike.
struct PlayerThinSlider: View {
    var value: Double
    var onChange: (Double) -> Void
    var onEnd: () -> Void = {}
    /// The drag was taken away (a system gesture, the view covered) without a release.
    var onCancel: () -> Void = {}
    /// A travelling sheen across the whole bar while a version switch fetches and measures the
    /// other cut: a wait with no fraction to draw, shown on the bar itself rather than beside it.
    var loading = false
    /// The span, as fractions of the track, the next Automix transition is planned to occupy —
    /// drawn as a brighter stretch of the unplayed bar.
    var transitionWindow: ClosedRange<Double>?
    var idleHeight: CGFloat = 7
    var activeHeight: CGFloat = 12

    @State private var dragging = false
    /// Resets on its own when the system takes the touch away, which `onEnded` never hears about.
    @GestureState private var touching = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let height = dragging ? activeHeight : idleHeight
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.26))
                if let window = transitionWindow, window.upperBound > window.lowerBound {
                    let from = width * min(max(window.lowerBound, 0), 1)
                    let to = width * min(max(window.upperBound, 0), 1)
                    Capsule().fill(Color.white.opacity(0.5))
                        .frame(width: max(to - from, 0))
                        .offset(x: from)
                }
                let filled = width * min(max(value, 0), 1)
                if filled > 0 && !loading {
                    Capsule().fill(Color.white.opacity(0.92))
                        .frame(width: min(max(filled, height), width))
                        .transition(.opacity)
                }
                if loading {
                    SliderSheen(reduceMotion: reduceMotion)
                        .clipShape(Capsule())
                        .transition(.opacity)
                }
            }
            .frame(height: height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touching) { _, touching, _ in touching = true }
                    .onChanged { gesture in
                        dragging = true
                        onChange(min(max(gesture.location.x / width, 0), 1))
                    }
                    .onEnded { _ in
                        dragging = false
                        onEnd()
                    }
            )
            .onChange(of: touching) { _, now in
                guard !now, dragging else { return }
                dragging = false
                onCancel()
            }
        }
        // Drawn and read left to right whatever the language, as Android's canvas-drawn bar is:
        // mirrored, the fill grew from the right while the finger was still read from the left.
        .environment(\.layoutDirection, .leftToRight)
        .frame(height: activeHeight + 22)
        .animation(.spring(response: 0.35, dampingFraction: 0.6), value: dragging)
        .animation(.easeInOut(duration: 0.45), value: loading)
    }
}

/// A band at the progress fill's brightness sweeping the bar about once a second, reversing at each
/// end rather than jumping back to the start.
private struct SliderSheen: View {
    let reduceMotion: Bool

    var body: some View {
        // A soft sweep: 30 frames a second is plenty, and at the display's full rate (120 on
        // ProMotion) it rebuilt this view every frame while a song loaded, beside everything else.
        TimelineView(.animation(minimumInterval: PlayerShimmerText.frameInterval, paused: reduceMotion)) { context in
            GeometryReader { proxy in
                let band = proxy.size.width * 0.34
                let cycle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2)
                // Held still in the middle under Reduce Motion: a paused sweep froze wherever the
                // clock happened to be, sometimes off the end of the bar.
                let t = reduceMotion ? 0.5 : (cycle < 1 ? cycle : 2 - cycle)
                let x = -band + t * (proxy.size.width + band)
                LinearGradient(colors: [.clear, .white.opacity(0.92), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: band)
                    .offset(x: x)
            }
        }
    }
}

// MARK: - Scrubber

/// The seek bar with a centered quality badge between elapsed time and remaining or total time.
/// Its own view: the position ticks four times a second and only this should redraw with it.
struct PlayerScrubberView: View {
    let scrub: PlayerScrub
    var loading = false
    var badge: PlaybackQualityBadge?

    @Environment(PlayerController.self) private var player

    var body: some View {
        let length = player.duration
        let duration = length.isFinite ? max(length, 0) : 0
        let shown = scrub.shown(position: player.position, duration: duration)
        let labels = PlayerTime.labels(fraction: shown, duration: duration)
        let showTotal = player.settings.showTotalDuration
        let trailing = showTotal ? PlayerTime.format(duration) : labels.remaining
        // VoiceOver says “remaining” in the selected language, so omit the visual minus sign.
        let spokenTime = String(trailing.trimmingPrefix("-"))
        let window = scrub.scrubbing ? nil : player.engine.transitionWindow.map { $0.start...$0.end }
        VStack(spacing: 0) {
            PlayerThinSlider(
                value: shown,
                onChange: { scrub.drag(to: $0) },
                onEnd: {
                    // On release only: ticking the whole way along the bar turns a scrub into a
                    // rattle, and the beat that matters is where the playhead landed.
                    let fraction = scrub.release()
                    Haptics.shared.play(.select)
                    player.seek(to: fraction * max(player.duration, 0))
                },
                onCancel: { scrub.cancel() },
                loading: loading,
                transitionWindow: window
            )
            ZStack {
                HStack {
                    Text(labels.elapsed)
                    Spacer()
                    Text(duration > 0 ? trailing : "--:--")
                }
                .font(AppTheme.Typeface.styled(.caption, .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
                .artworkInk()
                // Reserve the pill's vertical padding while the decoder is still measuring.
                .padding(.vertical, 2)
                if let badge {
                    PlayerQualityBadgeView(badge: badge)
                        .padding(.horizontal, 44)
                }
            }
            .offset(y: -9)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(badge.map { "\(L10n.nowPlaying), \($0.playerLabel)" } ?? L10n.nowPlaying)
        .accessibilityValue(duration > 0
            ? L10n.playbackProgress(elapsed: labels.elapsed, trailing: spokenTime, showTotal: showTotal)
            : labels.elapsed)
        .accessibilityAdjustableAction { direction in
            let step: TimeInterval = 10
            let target = direction == .increment ? player.position + step : max(player.position - step, 0)
            player.seek(to: min(target, duration))
        }
        .accessibilityIdentifier("nowPlaying.scrubber")
        .onChange(of: player.position) { _, position in
            scrub.positionDidChange(position, duration: duration)
        }
        .onChange(of: player.currentSong.map { "\($0.id)|\($0.videoId)" } ?? "") {
            scrub.trackDidChange()
        }
    }
}

/// Mirrored filled D shapes with the gap kept clear on glass.
private struct DolbyBadge: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for side in [CGFloat(1), -1] {
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: rect.midX + side * (x - 0.5) * rect.width, y: rect.minY + y * rect.height)
            }
            path.move(to: point(0, 0))
            path.addLine(to: point(0.15, 0))
            path.addCurve(to: point(0.433, 0.5), control1: point(0.305, 0), control2: point(0.433, 0.225))
            path.addCurve(to: point(0.15, 1), control1: point(0.433, 0.775), control2: point(0.305, 1))
            path.addLine(to: point(0, 1))
            path.closeSubpath()
        }
        return path
    }
}

struct PlayerQualityGlyph: View {
    let badge: PlaybackQualityBadge
    var compact = false

    var body: some View {
        Group {
            switch badge {
            case .dolbyAtmos:
                DolbyBadge().frame(width: compact ? 10 : 13, height: compact ? 7 : 9)
            case .lossless, .hiResLossless, .upgrading:
                Image("ic_lossless")
                    .resizable()
                    .frame(width: 15, height: 8)
            case .highQuality, .mediumQuality, .dataSaver:
                Image(systemName: "headphones").font(.caption2.weight(.semibold))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Keep the pulse local to the pending badge so playback ticks don't restart the animation.
struct PlayerQualityBadgeView: View {
    let badge: PlaybackQualityBadge
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if badge.isUpgrading && !settings.reduceAnimation && !reduceMotion {
            pill.phaseAnimator([false, true]) { content, dimmed in
                content.opacity(dimmed ? 0.45 : 1)
            } animation: { _ in .easeInOut(duration: 0.9) }
        } else {
            pill
        }
    }

    private var pill: some View {
        HStack(spacing: 4) {
            PlayerQualityGlyph(badge: badge)
            if badge.shimmers {
                PlayerShimmerText(text: badge.playerLabel, font: .caption.weight(.semibold), baseAlpha: 0.78)
            } else {
                Text(badge.playerLabel)
                    .font(.caption.weight(.medium))
            }
        }
        .foregroundStyle(.white.opacity(badge == .highQuality ? 0.7 : 0.9))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(.white.opacity(0.1), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// A highlight band sweeping the text every three seconds.
struct PlayerShimmerText: View {
    /// The frame rate every decorative sweep in the player is drawn at (this one, the seek bar's
    /// sheen, the lyrics skeleton): smooth for a slow band of light, and a quarter of the work of
    /// redrawing it on every frame of a 120 Hz display.
    static let frameInterval: TimeInterval = 1.0 / 30
    static let sweep: TimeInterval = 3
    /// How often it shines before it rests. It shone for the whole of every hi-res song.
    static let sweeps = 3

    let text: String
    var font: Font = .caption.weight(.semibold)
    var baseAlpha: Double = 0.55

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppSettings.self) private var settings
    @State private var rested = false

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(.white.opacity(baseAlpha))
            .task(id: text) {
                rested = false
                // Until the band is off the text, so nothing is seen to stop.
                let now = Date().timeIntervalSinceReferenceDate
                let end = ((now / Self.sweep).rounded(.down) + Double(Self.sweeps) + 1) * Self.sweep
                guard (try? await Task.sleep(for: .seconds(end - now))) != nil else { return }
                rested = true
            }
            .overlay {
                if !reduceMotion && !settings.reduceAnimation && !rested {
                    TimelineView(.animation(minimumInterval: Self.frameInterval)) { context in
                        GeometryReader { proxy in
                            let width = proxy.size.width
                            let band = width * 0.6
                            let progress = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.sweep) / Self.sweep
                            let center = -band + progress * (width + 2 * band)
                            LinearGradient(
                                stops: [
                                    .init(color: .white.opacity(baseAlpha), location: 0),
                                    .init(color: .white, location: 0.5),
                                    .init(color: .white.opacity(baseAlpha), location: 1),
                                ],
                                startPoint: .leading, endPoint: .trailing
                            )
                            .frame(width: band * 2)
                            .offset(x: center - band)
                        }
                        .mask(Text(text).font(font))
                    }
                }
            }
    }
}

// MARK: - Transport

/// Shuffle and repeat either side of the transport, as Apple Music lays them out: the Color player
/// theme's. The other themes keep them in the capsule under the queue.
struct PlayerTransportFlanks {
    var shuffleEnabled: Bool
    var repeatMode: RepeatMode
    var onToggleShuffle: () -> Void
    var onCycleRepeat: () -> Void
}

/// Previous, play/pause, next. `compact` is the landscape player on a phone.
struct PlayerTransportRow: View {
    @Environment(\.playerControlScale) private var controlScale
    @State private var shuffleTaps = PlayerTapThrottle(window: PlayerTapThrottle.shuffle)
    var isPlaying: Bool
    /// While the stream resolves and buffers, the play glyph would be a lie.
    var isLoading: Bool
    var previousEnabled: Bool
    var nextEnabled: Bool
    var compact = false
    /// Shuffle and repeat on the outside ends, or nil for the three buttons alone.
    var flanks: PlayerTransportFlanks? = nil
    var onPrevious: () -> Void
    var onPlayPause: () -> Void
    var onNext: () -> Void

    var body: some View {
        let skip: CGFloat = compact ? 30 : 36 * controlScale
        let play: CGFloat = compact ? 40 : 50 * controlScale
        let touch: CGFloat = compact ? 64 : 84 * controlScale
        HStack {
            if let flanks {
                flankButton(symbol: AppSymbol.shuffle, on: flanks.shuffleEnabled,
                            label: flanks.shuffleEnabled ? L10n.shuffleOn : L10n.shuffleOff,
                            identifier: "nowPlaying.transportShuffle") {
                    guard shuffleTaps.allow() else { return }
                    Haptics.shared.play(flanks.shuffleEnabled ? .toggleOff : .toggleOn)
                    flanks.onToggleShuffle()
                }
            }
            Spacer(minLength: 0)
            Button {
                Haptics.shared.play(.skipPrevious)
                onPrevious()
            } label: {
                Image(systemName: AppSymbol.previous)
                    .flipsForRightToLeftLayoutDirection(true)
                    .font(.system(size: skip))
                    .frame(width: touch * 0.75, height: touch)
            }
            .disabled(!previousEnabled)
            .opacity(previousEnabled ? 1 : 0.3)
            .accessibilityLabel(L10n.widgetPrevious)
            .accessibilityIdentifier("nowPlaying.previous")
            Spacer(minLength: 0)
            ZStack {
                if isLoading {
                    ProgressView().controlSize(.large).tint(.white)
                } else {
                    Button {
                        Haptics.shared.play(isPlaying ? .pause : .resume)
                        onPlayPause()
                    } label: {
                        Image(systemName: isPlaying ? AppSymbol.pause : AppSymbol.play)
                            .font(.system(size: play))
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: touch, height: touch)
                    }
                    .accessibilityLabel(isPlaying ? L10n.pause : L10n.play)
                    .accessibilityIdentifier("nowPlaying.playPause")
                }
            }
            .frame(width: touch, height: touch)
            Spacer(minLength: 0)
            Button {
                Haptics.shared.play(.skipNext)
                onNext()
            } label: {
                Image(systemName: AppSymbol.next)
                    .flipsForRightToLeftLayoutDirection(true)
                    .font(.system(size: skip))
                    .frame(width: touch * 0.75, height: touch)
            }
            .disabled(!nextEnabled)
            .opacity(nextEnabled ? 1 : 0.3)
            .accessibilityLabel(L10n.widgetNext)
            .accessibilityIdentifier("nowPlaying.next")
            Spacer(minLength: 0)
            if let flanks {
                flankButton(symbol: flanks.repeatMode == .one ? AppSymbol.repeatOne : AppSymbol.repeatAll,
                            on: flanks.repeatMode != .off, label: PlayerRepeatText.label(flanks.repeatMode),
                            identifier: "nowPlaying.transportRepeat") {
                    // Three states, so the buzz tracks the edges of the cycle.
                    switch flanks.repeatMode {
                    case .off: Haptics.shared.play(.toggleOn)
                    case .one: Haptics.shared.play(.toggleOff)
                    case .all: Haptics.shared.play(.select)
                    }
                    flanks.onCycleRepeat()
                }
            }
        }
        .buttonStyle(PlayerGlyphButtonStyle())
        .foregroundStyle(.white)
        .artworkInk()
        .animation(.easeOut(duration: 0.2), value: previousEnabled)
        .animation(.easeOut(duration: 0.2), value: nextEnabled)
    }
}

extension PlayerTransportRow {
    /// Shuffle or repeat at an end of the row: dimmed when off, lit on a soft rounded square when
    /// on, as Apple Music marks them.
    fileprivate func flankButton(symbol: String, on: Bool, label: String, identifier: String,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19 * controlScale, weight: .semibold))
                .foregroundStyle(.white.opacity(on ? 1 : 0.6))
                .frame(width: 34 * controlScale, height: 30 * controlScale)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.white.opacity(on ? 0.2 : 0))
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
        .animation(.easeOut(duration: 0.2), value: on)
    }
}

/// A glyph that dips when pressed, with a soft disc behind it, as Apple Music's transport does.
struct PlayerGlyphButtonStyle: ButtonStyle {
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let animate = !settings.reduceAnimation && !reduceMotion
        configuration.label
            .background(
                Circle()
                    .fill(.foreground.opacity(configuration.isPressed ? 0.12 : 0))
                    .padding(6)
            )
            .scaleEffect(animate && configuration.isPressed ? 0.86 : 1)
            .animation(animate ? .spring(response: 0.3, dampingFraction: 0.6) : nil, value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

// MARK: - Volume

/// The system volume between its two speaker glyphs. Draws Android's crisp `ThinSlider` directly
/// while syncing live with `AVAudioSession.outputVolume` and forwarding drags to `MPVolumeView`'s
/// internal `UISlider` so hardware volume changes on device and stays visible in all environments.
struct PlayerVolumeRow: View {
    var onDraggingChange: (Bool) -> Void = { _ in }
    @State private var volumeLevel: Double = Double(AVAudioSession.sharedInstance().outputVolume)

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: volumeLevel <= 0.005 ? "speaker.slash.fill" : "speaker.fill")
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 16)
            PlayerSystemVolumeSlider(onDraggingChange: onDraggingChange) { level in
                volumeLevel = level
            }
            .frame(height: 32)
            Image(systemName: "speaker.wave.3.fill")
                .frame(width: 18)
        }
        .font(.footnote)
        .foregroundStyle(.white.opacity(0.55))
        .artworkInk()
        .accessibilityElement(children: .contain)
    }
}

struct PlayerSystemVolumeSlider: View {
    /// A finger landed on the bar (true) or let go of it (false).
    var onDraggingChange: (Bool) -> Void = { _ in }
    var onLevelChange: (Double) -> Void = { _ in }
    var idleHeight: CGFloat = 6
    var activeHeight: CGFloat = 10

    @State private var observer = SystemVolumeObserver()
    @State private var dragging = false
    @State private var dragLevel: Double = Double(AVAudioSession.sharedInstance().outputVolume)
    @State private var requestedVolume: Float?

    private var shownLevel: Double {
        dragging ? dragLevel : observer.level
    }

    var body: some View {
        ZStack {
            // Keep a minimal non-zero-alpha `CentredVolumeView` mounted in the window hierarchy so
            // iOS exposes the system `UISlider` handle for hardware volume updates.
            HiddenSystemVolumeBridge(requestedVolume: $requestedVolume, onDraggingChange: onDraggingChange)
                .frame(width: 44, height: 28)
                .opacity(0.011)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            PlayerThinSlider(
                value: shownLevel,
                onChange: { next in
                    if !dragging {
                        dragging = true
                        onDraggingChange(true)
                    }
                    dragLevel = next
                    requestedVolume = Float(next)
                    onLevelChange(next)
                },
                onEnd: {
                    dragging = false
                    onDraggingChange(false)
                },
                onCancel: {
                    dragging = false
                    onDraggingChange(false)
                },
                idleHeight: idleHeight,
                activeHeight: activeHeight
            )
        }
        .onAppear {
            observer.start()
            onLevelChange(observer.level)
        }
        .onChange(of: observer.level) { _, newLevel in
            guard !dragging else { return }
            dragLevel = newLevel
            onLevelChange(newLevel)
        }
        .onDisappear {
            observer.stop()
            if dragging {
                dragging = false
                onDraggingChange(false)
            }
        }
        .accessibilityLabel("Volume")
        .accessibilityValue("\(Int((shownLevel * 100).rounded()))%")
    }

    /// No knob at all: a 1×1 clear point. Kept for `CentredVolumeView` / unit tests.
    static func thumb() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
    }
}

@MainActor
@Observable
private final class SystemVolumeObserver {
    private(set) var level: Double = Double(AVAudioSession.sharedInstance().outputVolume)
    @ObservationIgnored private var volumeObservation: NSKeyValueObservation?
    @ObservationIgnored private var routeObserver: NSObjectProtocol?

    func start() {
        guard volumeObservation == nil else { return }
        let session = AVAudioSession.sharedInstance()
        level = Double(session.outputVolume)
        volumeObservation = session.observe(\.outputVolume, options: [.initial, .new]) { [weak self] audioSession, _ in
            let current = Double(audioSession.outputVolume)
            DispatchQueue.main.async {
                self?.level = current
            }
        }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let current = Double(AVAudioSession.sharedInstance().outputVolume)
            MainActor.assumeIsolated {
                self?.level = current
            }
        }
    }

    func stop() {
        volumeObservation?.invalidate()
        volumeObservation = nil
        if let routeObserver {
            NotificationCenter.default.removeObserver(routeObserver)
            self.routeObserver = nil
        }
    }
}

private struct HiddenSystemVolumeBridge: UIViewRepresentable {
    @Binding var requestedVolume: Float?
    var onDraggingChange: (Bool) -> Void = { _ in }

    func makeUIView(context: Context) -> CentredVolumeView {
        let view = CentredVolumeView(frame: CGRect(x: 0, y: 0, width: 44, height: 28))
        view.onDraggingChange = onDraggingChange
        return view
    }

    func updateUIView(_ view: CentredVolumeView, context: Context) {
        view.onDraggingChange = onDraggingChange
        guard let target = requestedVolume else { return }
        if let slider = view.subviews.compactMap({ $0 as? UISlider }).first,
           abs(slider.value - target) > 0.002 {
            slider.setValue(target, animated: false)
            slider.sendActions(for: .valueChanged)
        }
        DispatchQueue.main.async {
            if requestedVolume == target {
                requestedVolume = nil
            }
        }
    }

    static func dismantleUIView(_ view: CentredVolumeView, coordinator: ()) {
        view.onDraggingChange(false)
    }
}

/// MPVolumeView lays its slider at the top of its bounds, at the slider's own height, so in the
/// 32 pt row the bar rode above the speaker glyphs' centre. The slider's place is the
/// view's documented override point; here it moves to the vertical centre.
final class CentredVolumeView: MPVolumeView {
    var onDraggingChange: (Bool) -> Void = { _ in }

    override func volumeSliderRect(forBounds bounds: CGRect) -> CGRect {
        Self.centred(super.volumeSliderRect(forBounds: bounds), in: bounds)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // MPVolumeView builds its own slider, and builds it again on a route change, so every
        // slider it holds is asked on every layout to report its touches, once.
        for slider in subviews.compactMap({ $0 as? UISlider }) where !slider.allTargets.contains(self) {
            slider.addTarget(self, action: #selector(touchBegan), for: .touchDown)
            slider.addTarget(self, action: #selector(touchEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        }
    }

    /// A slider rebuilt from under the finger never reports the touch ending: let go for it.
    override func willRemoveSubview(_ subview: UIView) {
        super.willRemoveSubview(subview)
        if (subview as? UISlider)?.isTracking == true { onDraggingChange(false) }
    }

    @objc private func touchBegan() { onDraggingChange(true) }
    @objc private func touchEnded() { onDraggingChange(false) }

    /// `rect` moved up or down until its centre sits on `bounds`' centre line; x and size kept.
    static func centred(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        rect.offsetBy(dx: 0, dy: bounds.midY - rect.midY)
    }
}

// MARK: - Round glyphs

/// The translucent disc used for the like control and the menu. `active` brightens the disc rather
/// than only the glyph: it sits on artwork of any colour, and a white icon on a white-ish sleeve
/// has no tint change left to make.
struct PlayerCircleGlyph: View {
    /// `disc` is the glass disc; the Color theme draws the heart `bare` and the menu on a `soft`
    /// see-through circle, as Apple Music and Vitrine do.
    enum Style { case disc, bare, soft }

    let symbol: String
    var active = false
    var style: Style = .disc

    var body: some View {
        switch style {
        case .disc: disc
        case .bare:
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        case .soft:
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.white.opacity(0.16)))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
    }

    private var disc: some View {
        let shape = Circle()
        return Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .contentTransition(.symbolEffect(.replace))
            .foregroundStyle(.white)
            .artworkInk()
            .frame(width: 34, height: 34)
            .background {
                PlayerGlassFill(shape: shape, fill: Color.white.opacity(active ? 0.14 : 0.04),
                                    tint: Color.black.opacity(0.18), fallback: Color.white.opacity(active ? 0.34 : 0.18))
            }
            .overlay {
                shape.strokeBorder(Color.white.opacity(active ? 0.30 : 0.14), lineWidth: 0.5)
            }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .animation(.easeOut(duration: 0.18), value: active)
    }
}

// MARK: - Tap windows

/// Drops a tap that lands inside the window of the last one. Toggling shuffle replaces the upcoming
/// stretch of the queue, and AutoPlay's work is heavier still: one tap is all a toggle can usefully
/// mean in that window, so the rest are dropped, haptic included (PlayerControls.kt).
struct PlayerTapThrottle {
    static let shuffle: TimeInterval = 0.4
    static let autoplay: TimeInterval = 0.7

    let window: TimeInterval
    private var last: Date?

    init(window: TimeInterval) {
        self.window = window
    }

    mutating func allow(now: Date = Date()) -> Bool {
        if let last, now.timeIntervalSince(last) < window { return false }
        last = now
        return true
    }
}

// MARK: - Lyrics / output / queue row

/// Output stays available in both layouts while Queue shows the playback controls inline.
struct PlayerActionRow: View {
    @Environment(AppSettings.self) private var settings
    let panes: PlayerPaneState
    var shuffleEnabled: Bool
    var repeatMode: RepeatMode
    var autoplayEnabled: Bool
    var party: PlayerPartyBadge
    var onToggleLyrics: () -> Void
    var onToggleQueue: () -> Void
    var onToggleShuffle: () -> Void
    var onCycleRepeat: () -> Void
    var onToggleAutoplay: () -> Void
    var onOpenOutput: () -> Void
    var onParty: () -> Void
    var controlsLocked = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var modeBadge: QueueModeIcon? {
        if repeatMode == .one { return .repeatOne }
        if shuffleEnabled { return .shuffle }
        if repeatMode == .all { return .repeatAll }
        return nil
    }

    private var queueStatus: String {
        guard !panes.queueOpen else { return "" }
        var labels: [String] = []
        if shuffleEnabled { labels.append(L10n.shuffleOn) }
        if repeatMode != .off { labels.append(PlayerRepeatText.label(repeatMode)) }
        if autoplayEnabled { labels.append(L10n.autoplayOn) }
        return labels.joined(separator: ", ")
    }

    var body: some View {
        HStack {
            BottomGlyph(symbol: AppSymbol.lyricsQuote, highlighted: panes.lyricsOpen,
                        label: panes.lyricsOpen ? L10n.closeLyrics : L10n.openLyrics) {
                Haptics.shared.play(.tap)
                onToggleLyrics()
            }
            .accessibilityIdentifier("nowPlaying.lyrics")
            Spacer(minLength: 8)
            if settings.showListenTogetherButton || party.inParty {
                outputPill
            } else {
                BottomGlyph(symbol: "headphones", label: L10n.audioOutput) {
                    Haptics.shared.play(.tap)
                    onOpenOutput()
                }
                .accessibilityIdentifier("nowPlaying.output")
            }
            Spacer(minLength: 8)
            BottomGlyph(symbol: AppSymbol.queue, highlighted: panes.queueOpen, label: L10n.upNext) {
                Haptics.shared.play(panes.queueOpen ? .tap : .expand)
                onToggleQueue()
            }
            .overlay {
                ZStack {
                    if !panes.queueOpen, let modeBadge { badge(modeBadge, bottom: false) }
                    if !panes.queueOpen, autoplayEnabled { badge(.autoplay, bottom: true) }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .animation(.easeInOut(duration: 0.18), value: panes.queueOpen)
                .animation(.easeInOut(duration: 0.18), value: modeBadge)
                .animation(.easeInOut(duration: 0.18), value: autoplayEnabled)
                .transaction { transaction in
                    if reduceMotion || settings.reduceAnimation {
                        transaction.animation = nil
                        transaction.disablesAnimations = true
                    }
                }
            }
            .accessibilityValue(queueStatus)
            .accessibilityActions {
                if !controlsLocked && !panes.queueOpen {
                    Button(shuffleEnabled ? L10n.shuffleOff : L10n.shuffleOn, action: onToggleShuffle)
                    Button(PlayerRepeatText.nextLabel(repeatMode), action: onCycleRepeat)
                    Button(autoplayEnabled ? L10n.autoplayOff : L10n.autoplayOn, action: onToggleAutoplay)
                }
            }
            .accessibilityIdentifier("nowPlaying.queue")
        }
    }

    private func badge(_ icon: QueueModeIcon, bottom: Bool) -> some View {
        icon
            .frame(width: 15, height: 15)
            .foregroundStyle(.white)
            .frame(width: 17, height: 17)
            .background(Color.black.opacity(0.55), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.28), lineWidth: 0.5))
            .id(icon)
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
            .offset(x: 14, y: bottom ? 12 : -12)
    }

    private var outputPill: some View {
        Pill {
            PillSegment(symbol: "headphones", highlighted: false, width: 64, label: L10n.audioOutput) {
                Haptics.shared.play(.tap)
                onOpenOutput()
            }
            .accessibilityIdentifier("nowPlaying.output")
            PillDivider()
            PillSegment(symbol: "person.fill", highlighted: party.inParty, width: 64,
                        trailing: party.inParty ? "\(party.members)" : nil,
                        label: party.inParty ? L10n.listenTogetherOpenCount(party.members) : L10n.listenTogetherOpen) {
                Haptics.shared.play(.tap)
                onParty()
            }
        }
    }
}

enum PlayerRepeatText {
    static func nextLabel(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: L10n.repeatAll
        case .all: L10n.repeatOne
        case .one: L10n.repeatOff
        }
    }

    static func label(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: return L10n.repeatOff
        case .all: return L10n.repeatAll
        case .one: return L10n.repeatOne
        }
    }
}

private struct BottomGlyph: View {
    let symbol: String
    var highlighted = false
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(.white.opacity(highlighted ? 1 : 0.78))
                .artworkInk()
                .frame(width: 44, height: 44)
                .background {
                    if highlighted {
                        PlayerGlassFill(shape: Circle(), fill: Color.white.opacity(0.14),
                                            tint: Color.white.opacity(0.08), fallback: Color.white.opacity(0.22))
                    }
                }
                .overlay {
                    if highlighted {
                        Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(PlayerBottomDiscButtonStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .animation(.easeOut(duration: 0.2), value: highlighted)
    }
}

private struct PlayerBottomDiscButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.90 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.68), value: configuration.isPressed)
    }
}

/// Several controls joined into one capsule by hairlines: the shape the player uses for a set of
/// choices that answer the same question.
private struct Pill<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        let shape = Capsule(style: .continuous)
        HStack(spacing: 0) { content }
            .frame(height: 44)
            .background {
                PlayerGlassFill(shape: shape, fill: Color.white.opacity(0.06),
                                    tint: Color.black.opacity(0.22), fallback: Color.white.opacity(0.14))
            }
            .overlay {
                shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
            }
            .clipShape(shape)
    }
}

private struct PillDivider: View {
    var body: some View {
        Rectangle().fill(Color.white.opacity(0.16)).frame(width: 0.5, height: 24)
    }
}

private struct PillSegment: View {
    let symbol: String
    var highlighted: Bool
    var width: CGFloat
    var trailing: String?
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                if let trailing {
                    Text(trailing).font(.footnote.weight(.bold))
                }
            }
            .foregroundStyle(.white.opacity(highlighted ? 1 : 0.75))
            .artworkInk()
            .frame(width: width, height: 44)
            .background(Color.white.opacity(highlighted ? 0.14 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .animation(.easeOut(duration: 0.2), value: highlighted)
    }
}

// MARK: - Party badge

/// The three facts about a Listen Together party the player draws.
struct PlayerPartyBadge: Hashable {
    var inParty = false
    var members = 0
    var hostFirstName: String?

    /// The host's first name, as the output line shortens the account's ("Kushagra's Jam").
    static func firstName(of displayName: String?) -> String? {
        guard let first = displayName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .first, !first.isEmpty else { return nil }
        return String(first)
    }

    var jamName: String {
        hostFirstName.map(L10n.listenTogetherJam) ?? L10n.listenTogetherJamUnnamed
    }
}

// MARK: - Output caption

/// The line under the controls: normally the output, and the party's name whenever there is one.
/// It shimmers when the device is receiving hi-res music at the quality it was sent in.
struct PlayerOutputCaption: View {
    let outputName: String
    var party: PlayerPartyBadge
    var shines: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if !party.inParty && shines {
                    PlayerShimmerText(text: outputName, font: .caption2.weight(.semibold))
                } else {
                    Text(party.inParty ? party.jamName : outputName)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                        .artworkInk()
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: 260)
            .frame(minHeight: 20)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("nowPlaying.outputCaption")
    }
}

// MARK: - Marquee

/// Keep punctuation outside the buttons. A linked band name may itself contain a comma or "&".
struct PlayerArtistSegment {
    let text: String
    let artist: ArtistCredit.Reference?

    static func line(for song: Song) -> [Self] {
        let text = song.artist
        var parts: [Self] = []
        var cursor = text.startIndex
        func append(_ range: Range<String.Index>, id: String?) {
            if cursor < range.lowerBound {
                parts.append(Self(text: String(text[cursor..<range.lowerBound]), artist: nil))
            }
            let name = String(text[range])
            parts.append(Self(text: name, artist: .init(name: name, browseId: id)))
            cursor = range.upperBound
        }

        // Source runs carry the original identities, even when a joiner is a localized word.
        for credit in song.artists where !credit.name.isEmpty {
            if let range = text.range(of: credit.name, options: .caseInsensitive, range: cursor..<text.endIndex) {
                append(range, id: credit.browseId)
            }
        }
        if parts.isEmpty {
            // Plain bylines and older saved queues only have a page ID for the lead artist.
            let separator = #/\s*[,，•·・、]\s*|\s+[&＆]\s+/#
            var start = text.startIndex
            func appendName(until end: String.Index) {
                let name = text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, let range = text.range(of: name, range: start..<end) else { return }
                append(range, id: parts.isEmpty && song.artists.isEmpty ? song.artistId : nil)
            }
            for cut in text.matches(of: separator) {
                appendName(until: cut.range.lowerBound)
                start = cut.range.upperBound
            }
            appendName(until: text.endIndex)
        }
        if cursor < text.endIndex { parts.append(Self(text: String(text[cursor...]), artist: nil)) }
        return parts
    }
}

/// Draw two copies of an overflowing line so its text and tap targets scroll as one.
struct PlayerMarqueeText: View {
    let text: String
    var font: Font
    var color: Color = .white
    var enabled = true
    var startDelay: TimeInterval = 0
    var onOverflowChange: (Bool) -> Void = { _ in }
    var credits: [PlayerArtistSegment] = []
    var onArtist: ((ArtistCredit.Reference) -> Void)?

    static let pointsPerSecond: CGFloat = 26
    static let gap: CGFloat = 48
    static let rest: TimeInterval = 5
    static let artistStagger: TimeInterval = 3

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppSettings.self) private var settings
    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    @State private var started = Date()
    /// The text is on its way across; it stands at its start the rest of the time, drawing nothing.
    @State private var travelling = false
    /// ``scroll(moving:travel:)`` is going round.
    @State private var looping = false
    /// Counts the times the music started again after the scrolling had stopped, to take it up.
    @State private var resumed = 0
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.scenePhase) private var scenePhase

    /// Nobody listening leaves it standing still.
    private var playing: Bool { player?.playWhenReady ?? true }
    private var overflowing: Bool { textWidth > boxWidth + 0.5 && boxWidth > 0 }
    private var scrolls: Bool {
        enabled && !reduceMotion && !settings.reduceAnimation && overflowing && scenePhase != .background
    }

    var body: some View {
        let moving = scrolls
        let running = moving && travelling
        let origin = started
        let travel = textWidth + Self.gap
        Text(text)
            .font(font)
            .lineLimit(1)
            .hidden()
            .overlay(alignment: .leading) {
                // 60 frames a second, and only on its way across: it redrew itself up to 120 times
                // a second for as long as the player was open, standing still or not.
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !running)) { context in
                    let elapsed = max(0, context.date.timeIntervalSince(origin))
                    let moved = running ? min(CGFloat(elapsed) * Self.pointsPerSecond, travel) : 0
                    HStack(spacing: Self.gap) {
                        line
                        if moving { line }
                    }
                    .fixedSize()
                    .offset(x: -moved)
                    .frame(width: boxWidth, alignment: .leading)
                    .mask { fade(moved: moved, travel: travel) }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boxWidth = $0 }
            .background {
                line.fixedSize().hidden().allowsHitTesting(false)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            }
            .clipped()
            .contentShape(Rectangle())
            .accessibilityRepresentation {
                if onArtist != nil { line } else { Text(text) }
            }
            .onChange(of: overflowing, initial: true) { _, value in onOverflowChange(value) }
            .onChange(of: playing) { _, now in
                if now, !looping { resumed += 1 }
            }
            .task(id: "\(text)|\(moving)|\(textWidth)|\(startDelay)|\(resumed)") { await scroll(moving: moving, travel: travel) }
    }

    /// Across, a rest, and across again, for as long as the music plays. Paused halfway, the text
    /// finishes its way and stands still.
    private func scroll(moving: Bool, travel: CGFloat) async {
        travelling = false
        looping = moving
        guard moving else { return }
        do {
            try await Task.sleep(for: .seconds(startDelay))
            while playing {
                started = Date()
                travelling = true
                try await Task.sleep(for: .seconds(Double(travel / Self.pointsPerSecond)))
                travelling = false
                try await Task.sleep(for: .seconds(Self.rest))
            }
            looping = false
        } catch {
            // Another song or size: the run that replaced this one is already going round.
        }
    }

    @ViewBuilder
    private var line: some View {
        if let onArtist {
            HStack(spacing: 0) {
                ForEach(Array(credits.enumerated()), id: \.offset) { index, segment in
                    if let artist = segment.artist {
                        Button { onArtist(artist) } label: {
                            Text(verbatim: segment.text).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(.isLink)
                        .accessibilityIdentifier(index == 0 ? "nowPlaying.artist" : "nowPlaying.artist.\(index)")
                    } else {
                        Text(verbatim: segment.text).accessibilityHidden(true)
                    }
                }
            }
            .font(font).foregroundStyle(color).lineLimit(1)
        } else {
            Text(text).font(font).foregroundStyle(color).lineLimit(1)
        }
    }

    @ViewBuilder
    private func fade(moved: CGFloat, travel: CGFloat) -> some View {
        if overflowing {
            let leading = min(max(min(moved, travel - moved) / 14, 0), 1)
            HStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(1 - leading), .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 12)
                Rectangle().fill(.black)
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 18)
            }
        } else {
            Rectangle().fill(.black)
        }
    }
}
