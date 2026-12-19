// Ported from ACOPS1206's BitChord-iOS fork (branch claude/feat-player-backdrop-drift), adapted from LiquidTune.
import Darwin
import Dispatch

// Adapted from LiquidTune's BassMonitor (ACOPS1206/LiquidTune, App/PlaybackEngine.swift).

/// Listens for the beat of the bass — a kick drum, a bass note's attack — in the audio it is handed,
/// and says when the last one was and how hard it hit. Nothing is changed: the samples go on to
/// the next stage exactly as they came, so this stage is not one of ``DSPStage`` and is not
/// counted in ``SignalAlteration``.
///
/// The signal is mixed down to mono and cut to roughly 40–175 Hz (a difference of two one-pole low
/// passes). Its power is averaged over 25 ms windows, and a window is a beat when it is clearly
/// above a slowly following average of the recent ones, is still rising from the window before,
/// and is a fair share of the whole signal's power (so a quiet rumble under a loud, bass-less
/// passage is not one). A beat then rests for four windows (100 ms) before the next can count.
///
/// Off by default: while off, `process` returns before it reads a sample. Turn it on only while
/// something on screen is drawing the beat.
///
/// Threading follows ``FloatAudioProcessor``: `process` runs on the audio thread and never
/// allocates, locks or logs; ``isEnabled`` and ``latestEvent`` are lock-free and safe from any
/// thread.
public final class BassOnsetDetector: FloatAudioProcessor, @unchecked Sendable {
    /// The beat's age is the milliseconds on this clock; replaceable so a test can fix it.
    public typealias Clock = @Sendable () -> UInt64

    private let enabledWord = AtomicWord(0)
    private let eventWord = AtomicWord(0)
    private let clock: Clock

    // Audio thread only, after `configure`.
    private var samplesPerWindow = 0
    private var highCoefficient: Float = 0
    private var lowCoefficient: Float = 0
    private var upper: Float = 0
    private var lower: Float = 0
    private var energy: Float = 0
    private var totalEnergy: Float = 0
    private var count = 0
    private var baseline: Float = 0
    private var previous: Float = 0
    private var cooldown = 0

    /// Windows of this length decide whether there was a beat.
    public static let windowSeconds = 0.025
    /// The band the beat is heard in.
    public static let bandHz: ClosedRange<Double> = 42...175
    /// Windows a beat rests for before the next can count.
    static let cooldownWindows = 4

    public init(clock: @escaping Clock = BassOnsetDetector.uptimeMilliseconds) {
        self.clock = clock
    }

    /// Milliseconds since boot, which is what ``Event/timeMs`` is on unless a clock is injected.
    public static let uptimeMilliseconds: Clock = { DispatchTime.now().uptimeNanoseconds / 1_000_000 }

    // MARK: Reading

    /// Whether the detector is listening. Any thread.
    public var isEnabled: Bool {
        get { enabledWord.load() != 0 }
        set {
            enabledWord.store(newValue ? 1 : 0)
            if !newValue { eventWord.store(0) }
        }
    }

    /// The last beat, as ``Event/packed``: its time in the high bits and its strength in the low
    /// eight, or 0 for none yet. A reader that sees the same number twice has seen one beat.
    public var latestEvent: UInt64 { UInt64(bitPattern: eventWord.load()) }

    public struct Event: Equatable, Sendable {
        /// When the beat was heard, on the detector's clock.
        public let timeMs: UInt64
        /// How hard, 82…255.
        public let strength: UInt8

        public init(timeMs: UInt64, strength: UInt8) {
            self.timeMs = timeMs
            self.strength = strength
        }

        public init?(packed: UInt64) {
            guard packed != 0 else { return nil }
            self.init(timeMs: packed >> 8, strength: UInt8(packed & 0xff))
        }

        public var packed: UInt64 { timeMs << 8 | UInt64(strength) }
    }

    /// The last beat, or nil before the first.
    public var latest: Event? { Event(packed: latestEvent) }

    // MARK: FloatAudioProcessor

    public func configure(sampleRate: Double, channelCount: Int) {
        flush()
        eventWord.store(0)
        guard sampleRate.isFinite, (8_000...384_000).contains(sampleRate), channelCount > 0 else {
            samplesPerWindow = 0
            return
        }
        samplesPerWindow = max(1, Int(sampleRate * Self.windowSeconds))
        highCoefficient = Float(1 - exp(-2 * Double.pi * Self.bandHz.upperBound / sampleRate))
        lowCoefficient = Float(1 - exp(-2 * Double.pi * Self.bandHz.lowerBound / sampleRate))
    }

    public func process(_ channels: DSPChannels) {
        guard samplesPerWindow > 0, channels.frameCount > 0, enabledWord.load() != 0 else { return }
        let stride = channels.stride
        let left = channels.base(of: 0)
        let right = channels.channelCount > 1 ? channels.base(of: 1) : left
        for frame in 0..<channels.frameCount {
            let mixed = (left[frame * stride] + right[frame * stride]) * 0.5
            guard mixed.isFinite else { continue }
            let sample = max(-1, min(1, mixed))
            upper += highCoefficient * (sample - upper)
            lower += lowCoefficient * (sample - lower)
            let bass = upper - lower
            energy += bass * bass
            totalEnergy += sample * sample
            count += 1
            if count == samplesPerWindow { finishWindow() }
        }
    }

    public func flush() {
        upper = 0
        lower = 0
        energy = 0
        totalEnergy = 0
        count = 0
        baseline = 0
        previous = 0
        cooldown = 0
    }

    public func reset() {
        flush()
        samplesPerWindow = 0
        eventWord.store(0)
    }

    // MARK: Windows

    private func finishWindow() {
        let power = energy / Float(count)
        let broadbandPower = totalEnergy / Float(count)
        if cooldown == 0, Self.isBeat(power: power, baseline: baseline, previous: previous, broadband: broadbandPower) {
            let event = Event(timeMs: clock(), strength: Self.strength(ofPower: power))
            eventWord.store(Int64(bitPattern: event.packed))
            cooldown = Self.cooldownWindows
        }
        cooldown = max(0, cooldown - 1)
        baseline += 0.04 * (power - baseline)
        previous = power
        energy = 0
        totalEnergy = 0
        count = 0
    }

    // How easily a beat is heard. Loosened from 0.00015 / 2.3 / 1.18 / 0.095 after a screen recording
    // showed the backdrop all but still through seven seconds of a song with a steady bass line.
    static let minimumPower: Float = 0.00005
    static let baselineMultiple: Float = 1.75
    static let risingBy: Float = 1.10
    static let shareOfSignal: Float = 0.06

    /// Whether a window with this bass `power` is a beat: well above `baseline`, still rising from
    /// the `previous` window, and a fair share of the `broadband` power.
    static func isBeat(power: Float, baseline: Float, previous: Float, broadband: Float) -> Bool {
        power > max(minimumPower, baseline * baselineMultiple) && power > previous * risingBy && power > broadband * shareOfSignal
    }

    static func strength(ofPower power: Float) -> UInt8 {
        UInt8(min(255, max(82, power.squareRoot() * 1300)))
    }
}
