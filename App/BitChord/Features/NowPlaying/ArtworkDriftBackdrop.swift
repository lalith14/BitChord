// Ported from ACOPS1206's BitChord-iOS fork (branch claude/feat-player-backdrop-drift), adapted from LiquidTune.
import AudioDSP
import SwiftUI
import UIKit

// Adapted from LiquidTune's ArtworkDrift (ACOPS1206/LiquidTune, App/PlayerScreen.swift), whose
// orbit speeds and layer proportions come from the author's earlier web player.
//
// The cover, shrunk to one small tile, is laid over the player four times at different sizes and
// turns, two of them circling the middle, then blurred into soft clouds of the cover's own colours
// that move slowly while the music plays and stand still when it is paused. It lies over the
// backdrop that is already there (the mesh, or the blurred cover behind the lyrics and the queue).
//
// The layers are drawn at a quarter of the screen's size and scaled up: a blur that wide is the
// expensive part, and at a quarter of the size it costs a sixteenth as much for the same look.
// (A beat's swell, blurred up to four times over, is drawn at an eighth.)
//
// On each beat of the bass (see ArtworkBassRegion and DSP's BassOnsetDetector) one part of the cover
// swells: the colours already on the backdrop there are drawn again, enlarged about that part and a
// little stronger, over a fifth of a second, and settle back over a second, moving with the layers
// they are part of. No colour is added that was not there.

/// Where the player hears the bass from: whether to listen, and the newest beat.
struct BassBeatFeed {
    /// Turns the detector on while the backdrop wants beats, off after.
    var listen: @MainActor (Bool) -> Void
    /// The newest beat, as `BassOnsetDetector.Event.packed`; 0 for none.
    var latest: @MainActor () -> UInt64
}

/// The drifting colours over the player's backdrop, from `image` (the cover), moving while
/// `playing`.
struct ArtworkDriftBackdrop: View {
    let image: UIImage?
    let playing: Bool
    /// Nil draws no beats.
    var bass: BassBeatFeed?

    @State private var tile: UIImage?
    @State private var region: ArtworkBassRegion?
    @State private var beat: UInt64 = 0

    var body: some View {
        ZStack {
            if let tile {
                ArtworkDrift(tile: tile, playing: playing, region: region, beat: beat)
                    .id(ObjectIdentifier(tile))
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.6), value: tile.map(ObjectIdentifier.init))
        .task(id: image.map(ObjectIdentifier.init)) {
            let made = await image?.byPreparingThumbnail(ofSize: CGSize(width: 192, height: 192))
            region = made.flatMap(ArtworkBassRegion.make(from:))
            tile = made
        }
        .task(id: listens) {
            beat = 0
            guard listens, let bass else { return }
            bass.listen(true)
            defer { bass.listen(false) }
            while !Task.isCancelled {
                let event = bass.latest()
                if ArtworkBassPulse.isNew(event, after: beat, nowMs: BassOnsetDetector.uptimeMilliseconds()) {
                    beat = event
                }
                do { try await Task.sleep(for: ArtworkBassPulse.pollInterval) } catch { return }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Beats are heard only while there is a cover region to light and the music is playing.
    private var listens: Bool {
        bass != nil && region != nil && playing
    }
}

/// Whether the drifting backdrop is drawn at all: it is a setting, and it stands down for anything
/// that asks the app to move or blur less, and for the legacy blobs (which are a backdrop of their
/// own). Low Power Mode stops it only when the listener asked for that (`offInLowPower`).
enum ArtworkDriftPolicy {
    static func isOn(
        enabled: Bool,
        reduceAnimation: Bool,
        reduceDynamicBlur: Bool,
        legacyMesh: Bool,
        lowPowerMode: Bool = false,
        offInLowPower: Bool = false
    ) -> Bool {
        enabled && !reduceAnimation && !reduceDynamicBlur && !legacyMesh && !(offInLowPower && lowPowerMode)
    }
}

private struct ArtworkDrift: View {
    let tile: UIImage
    let playing: Bool
    let region: ArtworkBassRegion?
    let beat: UInt64

    @State private var elapsed: TimeInterval = 0
    @State private var started: Date?
    @State private var swelling = ArtworkBassSwell()
    /// A beat is rising or falling.
    @State private var pulsing = false

    /// How much smaller than the screen the layers are drawn.
    private static let reduction: CGFloat = 4
    /// The same for a beat's swell, which is blurred again through its mask.
    private static let pulseReduction: CGFloat = 8
    /// 15 frames a second: the layers move about two points a frame, under a blur of 75.
    private static let driftInterval = 1.0 / 15
    private static let blurRadius: CGFloat = 75
    private static let opacity = 0.34

    typealias Layer = ArtworkDriftLayers.Layer

    var body: some View {
        GeometryReader { proxy in
            let small = CGSize(width: max(proxy.size.width / Self.reduction, 1),
                               height: max(proxy.size.height / Self.reduction, 1))
            ZStack {
                TimelineView(.animation(minimumInterval: Self.driftInterval, paused: !playing)) { timeline in
                    let time = drifted(at: timeline.date)
                    Canvas { context, size in
                        let resolved = context.resolve(Image(uiImage: tile))
                        for layer in ArtworkDriftLayers.at(size: size, time: time) {
                            Self.paint(resolved, tile: tile.size, in: context, layer: layer)
                        }
                    }
                    .frame(width: small.width, height: small.height)
                    .blur(radius: Self.blurRadius / Self.reduction)
                    .saturation(1.25)
                    .brightness(-0.12)
                    .scaleEffect(Self.reduction, anchor: .topLeading)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                    .clipped()
                    .opacity(Self.opacity)
                }
                if let region {
                    pulse(region, full: proxy.size)
                }
            }
        }
        .onChange(of: playing, initial: true) { _, active in
            let now = Date()
            if active {
                started = now
            } else if let started {
                elapsed += max(0, now.timeIntervalSince(started))
                self.started = nil
            }
        }
        .onChange(of: beat) { _, beat in
            guard beat != 0 else { return }
            let now = Date()
            // From wherever the last beat still stands, so one on its heels doesn't jump.
            swelling = ArtworkBassSwell(began: now, from: pulsing ? swelling.intensity(at: now) : 0,
                                        peak: ArtworkBassPulse.peak(strength: ArtworkBassPulse.strength(of: beat)))
            pulsing = swelling.peak > 0 || swelling.from > 0
        }
        .task(id: beat) {
            guard (try? await Task.sleep(for: .seconds(ArtworkBassSwell.seconds))) != nil else { return }
            pulsing = false
        }
    }

    /// How far into its drift the backdrop is at `date`: it stands still while paused.
    private func drifted(at date: Date) -> TimeInterval {
        elapsed + (started.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }

    /// The cover's own colours at the region, enlarged on each `beat` and settling back. Drawn like
    /// the layers, through the same filters and the same four turns and orbits, so what grows is what
    /// is already there, on its part of the cover; only the region's soft mask lets it through.
    ///
    /// Its own clock, running only while a beat rises and falls: up to four blurs are drawn a frame,
    /// so it goes at 30 frames a second rather than the screen's own rate, at an eighth of the
    /// screen's size.
    private func pulse(_ region: ArtworkBassRegion, full: CGSize) -> some View {
        let small = CGSize(width: max(full.width / Self.pulseReduction, 1), height: max(full.height / Self.pulseReduction, 1))
        return TimelineView(.animation(minimumInterval: 1 / 30, paused: !pulsing)) { timeline in
            let intensity = pulsing ? swelling.intensity(at: timeline.date) : 0
            if intensity > 0.002 {
                let time = drifted(at: timeline.date)
                ZStack {
                    swell(masks: region.masks, centroid: region.centroid, intensity: intensity, small: small, full: full, time: time,
                          growth: ArtworkBassPulse.growth, brightness: ArtworkBassPulse.brightness(gain: region.gain),
                          opacity: Double(min(0.9, ArtworkBassPulse.peakOpacity * region.weight * region.gain)),
                          floor: ArtworkBassPulse.spreadFloor)
                    // The cover's black part, grown on its own and darker, so a skyline or a night
                    // sky is seen to swell and not only the colours around it.
                    if let dark = region.dark {
                        swell(masks: dark.masks, centroid: dark.centroid, intensity: intensity, small: small, full: full, time: time,
                              growth: ArtworkBassPulse.darkGrowth, brightness: ArtworkBassPulse.darkBrightness,
                              opacity: ArtworkBassPulse.darkOpacity(share: dark.share), floor: 0)
                    }
                }
            }
        }
        .frame(width: full.width, height: full.height)
        .clipped()
    }

    /// One enlarged copy of the cover, shown only through `masks` (the part's growth stages) and
    /// `floor`, the faint share of it that reaches the rest of the backdrop.
    private func swell(masks: [UIImage], centroid: CGPoint, intensity: CGFloat, small: CGSize, full: CGSize, time: TimeInterval,
                       growth: CGFloat, brightness: Double, opacity: Double, floor: Double) -> some View {
        let zoom = 1 + growth * intensity
        return Canvas { context, size in
            let resolved = context.resolve(Image(uiImage: tile))
            for layer in ArtworkDriftLayers.at(size: size, time: time).prefix(1) {
                Self.paint(resolved, tile: tile.size, in: context, layer: layer, zoom: zoom, about: centroid)
            }
        }
        .frame(width: small.width, height: small.height)
        .blur(radius: Self.blurRadius / Self.pulseReduction)
        .saturation(1.25)
        .brightness(brightness)
        .scaleEffect(Self.pulseReduction, anchor: .topLeading)
        .frame(width: full.width, height: full.height, alignment: .topLeading)
        .clipped()
        .opacity(opacity * Double(intensity))
        .mask {
            Canvas { context, size in
                // A faint floor under the region, so the swell spreads over the whole backdrop and
                // the region leads it, instead of one tight clump.
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(white: floor))
                let stages = ArtworkBassPulse.stages(intensity: intensity, count: masks.count)
                let inner = context.resolve(Image(uiImage: masks[stages.lower]))
                let outer = context.resolve(Image(uiImage: masks[stages.upper]))
                var overlay = context
                overlay.opacity = stages.blend
                for layer in ArtworkDriftLayers.at(size: size, time: time).prefix(1) {
                    Self.paint(inner, tile: tile.size, in: context, layer: layer, zoom: zoom, about: centroid)
                    Self.paint(outer, tile: tile.size, in: overlay, layer: layer, zoom: zoom, about: centroid)
                }
            }
            .frame(width: small.width, height: small.height)
            .blur(radius: 110 / Self.pulseReduction)
            .luminanceToAlpha()
            .scaleEffect(Self.pulseReduction, anchor: .topLeading)
            .frame(width: full.width, height: full.height, alignment: .topLeading)
        }
    }

    /// One layer of `image`, optionally enlarged by `zoom` about `about` (fractions of the tile).
    private static func paint(_ image: GraphicsContext.ResolvedImage, tile: CGSize, in context: GraphicsContext, layer: Layer,
                              zoom: CGFloat = 1, about: CGPoint = CGPoint(x: 0.5, y: 0.5)) {
        guard tile.width > 0, tile.height > 0 else { return }
        var drawing = context
        drawing.translateBy(x: layer.center.x, y: layer.center.y)
        drawing.rotate(by: .radians(layer.angle))
        let scale = layer.edge / min(tile.width, tile.height)
        let width = tile.width * scale
        let height = tile.height * scale
        if zoom != 1 {
            let pivot = CGPoint(x: (about.x - 0.5) * width, y: (about.y - 0.5) * height)
            drawing.translateBy(x: pivot.x, y: pivot.y)
            drawing.scaleBy(x: zoom, y: zoom)
            drawing.translateBy(x: -pivot.x, y: -pivot.y)
        }
        drawing.draw(image, in: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
    }
}

/// One beat's rise and fall.
struct ArtworkBassSwell {
    var began = Date.distantPast
    /// Where it starts from: what was left of the beat before.
    var from: CGFloat = 0
    var peak: CGFloat = 0

    static let seconds = ArtworkBassPulse.riseSeconds + ArtworkBassPulse.fallSeconds
    private static let rise = UnitCurve.bezier(startControlPoint: .init(x: 0.18, y: 0.72), endControlPoint: .init(x: 0.32, y: 1))
    private static let fall = UnitCurve.bezier(startControlPoint: .init(x: 0.24, y: 0.08), endControlPoint: .init(x: 0.36, y: 1))

    func intensity(at date: Date) -> CGFloat {
        let time = max(0, date.timeIntervalSince(began))
        let value: Double
        if time < ArtworkBassPulse.riseSeconds {
            value = Double(from) + Double(peak - from) * Self.rise.value(at: time / ArtworkBassPulse.riseSeconds)
        } else {
            value = Double(peak) * (1 - Self.fall.value(at: min(1, (time - ArtworkBassPulse.riseSeconds) / ArtworkBassPulse.fallSeconds)))
        }
        return CGFloat(min(1, max(0, value)))
    }
}

/// Where the four layers are, `time` seconds into playing.
enum ArtworkDriftLayers {
    struct Layer: Equatable {
        let center: CGPoint
        let angle: Double
        let edge: CGFloat
    }

    /// Two layers fixed to the middle and turning, two circling it, each at its own speed.
    static func at(size: CGSize, time: TimeInterval) -> [Layer] {
        let edge = max(size.width, size.height)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let outerOrbit = time * 0.16 + 0.7
        let innerOrbit = -time * 0.13 + 3
        return [
            Layer(center: center, angle: 0.31 + time * 0.09, edge: edge * 1.46),
            Layer(center: center, angle: -0.58 - time * 0.23, edge: edge * 0.81),
            Layer(center: CGPoint(x: center.x + cos(outerOrbit) * edge * 0.24,
                                  y: center.y + sin(outerOrbit) * edge * 0.24),
                  angle: 0.42 + time * 0.17, edge: edge * 0.51),
            Layer(center: CGPoint(x: center.x + cos(innerOrbit) * edge * 0.29,
                                  y: center.y + sin(innerOrbit) * edge * 0.29),
                  angle: -0.24 - time * 0.14, edge: edge * 0.27),
        ]
    }
}
