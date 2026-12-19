import BitChordCore
import Lyrics
import SwiftUI

/// The lyrics offset's controls, apart from the view so the rules are testable (Android:
/// LyricsOffsetSheet.kt writing `AppSettings.lyricsOffsetMs`). Positive values delay the lyrics:
/// +500 ms moves the highlight later.
@MainActor
struct LyricsOffsetControl {
    let settings: AppSettings

    var offsetMs: Int { settings.lyricsOffsetMs }
    var readout: String { LyricsOffset.formatted(offsetMs, locale: LanguageBundle.locale) }
    var canDecrease: Bool { LyricsOffset.canDecrease(offsetMs) }
    var canIncrease: Bool { LyricsOffset.canIncrease(offsetMs) }
    var canReset: Bool { offsetMs != 0 }
    var fraction: Double { Double(LyricsOffset.fraction(forOffset: offsetMs)) }

    func decrease() { settings.lyricsOffsetMs = LyricsOffset.decreased(offsetMs) }
    func increase() { settings.lyricsOffsetMs = LyricsOffset.increased(offsetMs) }
    func reset() { settings.lyricsOffsetMs = 0 }
    /// The slider snaps to the buttons' 100 ms step.
    func setFraction(_ fraction: Double) {
        let snapped = LyricsOffset.offset(forFraction: Float(fraction))
        if snapped != offsetMs { settings.lyricsOffsetMs = snapped }
    }
}

/// A content-sized player sheet for moving synced lyrics earlier or later.
struct LyricsOffsetSheet: View {
    var tintWash: Color? = nil

    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let control = LyricsOffsetControl(settings: settings)
        VStack(spacing: 18) {
            let header = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout())
            header {
                Text(L10n.lyricsOffset)
                    .font(.title3.bold())
                    .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .center : .leading)
                    .accessibilityAddTraits(.isHeader)
                Button {
                    Haptics.shared.play(.tap)
                    control.reset()
                } label: {
                    Label(L10n.lyricsOffsetReset, systemImage: "arrow.counterclockwise")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                        .liquidGlassSurface(in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!control.canReset)
                .opacity(control.canReset ? 1 : 0.7)
                .accessibilityIdentifier("lyricsOffset.reset")
            }

            HStack(spacing: 12) {
                OffsetStepButton(symbol: "minus", accessibility: L10n.decreaseLyricsOffset,
                                 enabled: control.canDecrease, action: control.decrease)
                    .accessibilityIdentifier("lyricsOffset.decrease")
                Text(control.readout)
                    .font(.system(.largeTitle, design: .rounded, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity)
                    .contentTransition(.numericText(value: Double(control.offsetMs)))
                    .animation(reduceMotion ? nil : .snappy, value: control.offsetMs)
                    .accessibilityIdentifier("lyricsOffset.readout")
                OffsetStepButton(symbol: "plus", accessibility: L10n.increaseLyricsOffset,
                                 enabled: control.canIncrease, action: control.increase)
                    .accessibilityIdentifier("lyricsOffset.increase")
            }

            VStack(spacing: 4) {
                offsetSlider(control)
                    .tint(.white)
                    .accessibilityLabel(L10n.lyricsOffset)
                    .accessibilityValue(control.readout)
                    .accessibilityHint(L10n.lyricsOffsetDescription)
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: control.increase()
                        case .decrement: control.decrease()
                        @unknown default: break
                        }
                    }
                HStack {
                    Text(L10n.lyricsOffsetEarlier)
                    Spacer(minLength: 12)
                    Text(L10n.lyricsOffsetLater)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.82))
                .padding(.horizontal, 2)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 18)
        .frame(maxWidth: 640)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics.offsetSheet")
        .fittedSheet()
        .presentationCornerRadius(26)
        .presentationBackground { PlayerSheetGlassBackdrop(tintWash: tintWash) }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func offsetSlider(_ control: LyricsOffsetControl) -> some View {
        // The binding snaps to 100 ms without drawing a tick for every step.
        let fraction = Binding(get: { control.fraction }, set: control.setFraction)
        if #available(iOS 26.0, *) {
            Slider(value: fraction, in: 0...1, neutralValue: 0.5) {
                Text(L10n.lyricsOffset)
            }
            .labelsHidden()
        } else {
            Slider(value: fraction, in: 0...1)
        }
    }
}

private struct OffsetStepButton: View {
    let symbol: String
    let accessibility: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.shared.play(.select)
            action()
        } label: {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .frame(width: 48, height: 48)
                .liquidGlassSurface(in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityLabel(accessibility)
    }
}

/// The dark frosted ground every player drawer stands on (Android: HazeMaterials.regular over
/// #141414, then #121212 at 90 %; solid #121212 with Reduce dynamic blur).
struct PlayerDrawerBackground: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        ZStack {
            if settings.reduceDynamicBlur {
                Color(red: 0x12 / 255, green: 0x12 / 255, blue: 0x12 / 255)
            } else {
                ScrubbedBlurView(style: .dark, intensity: 0.48)
                Color(red: 0x12 / 255, green: 0x12 / 255, blue: 0x12 / 255).opacity(0.72)
            }
        }
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
    }
}
