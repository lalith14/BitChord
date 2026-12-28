import Foundation

/// How long a song somebody wants to hear waits for its ranked sources' copy before YouTube starts it.
///
/// - Everybody gets `base` (two seconds).
/// - A source that has given its link, with only the sound still to come, gets as long again: over 13
///   of the owner's late starts, 9 were ready by then, and the song starts in lossless from its first
///   note instead of being swapped mid-song.
/// - YouTube isn't chosen while its own copy still can't start (a weak link), as that only swapped one
///   silence for another while the lossless copy lay ready: whichever can start first does.
///
/// Sources that all said they don't have the song end the wait at once, elsewhere; this only times
/// the ones still looking.
public final class StartWait: @unchecked Sendable {
    /// Whether YouTube's copy of the song being resolved could start now. Set by the player around the
    /// resolve, as it is the one getting that copy ready; nil counts as ready.
    @TaskLocal public static var youTubeReady: (@Sendable () -> Bool)?

    /// The longest YouTube's copy is waited on: past it the player opens it as it is.
    static let unreadyLimit: Duration = .seconds(12)
    /// A source whose sound has just come is no longer "on its way" a moment before its answer
    /// reaches whoever waits for it.
    static let handover: Duration = .milliseconds(200)

    private let started: ContinuousClock.Instant
    private let base: Duration
    private let lock = NSLock()
    private var lastOnItsWay: ContinuousClock.Instant?
    private var linkSeen = false
    private var ready = true

    public init(since started: ContinuousClock.Instant, base: Duration) {
        self.started = started
        self.base = base
    }

    /// Whether the song should stop waiting. Asked every few hundredths of a second.
    public func isOver(soundOnItsWay: Bool, youTubeReady: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        lock.withLock {
            let waited = started.duration(to: now)
            if soundOnItsWay {
                lastOnItsWay = now
                linkSeen = true
            }
            ready = youTubeReady
            if waited < base { return false }
            let coming = lastOnItsWay.map { $0.duration(to: now) < Self.handover } ?? false
            if coming, waited < base * 2 { return false }
            return youTubeReady || waited >= Self.unreadyLimit
        }
    }

    /// Whether the usual wait has run out.
    public func isPastBase(now: ContinuousClock.Instant = .now) -> Bool { started.duration(to: now) >= base }

    /// What the wait went by, for the log.
    public var summary: String {
        lock.withLock {
            "a source " + (linkSeen ? "had" : "hadn't") + " given its link, YouTube's copy " + (ready ? "could start" : "couldn't start yet")
        }
    }
}
