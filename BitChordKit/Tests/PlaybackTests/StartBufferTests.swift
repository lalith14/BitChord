import XCTest
@testable import Playback

/// The first start of a stream waiting on its bytes: on half a second only while the buffer fills
/// faster than it plays, otherwise the track sounds, runs dry and stalls at once.
@MainActor
final class StartBufferTests: XCTestCase {
    private let origin = ContinuousClock.now

    private func reading(after ms: Int, end: TimeInterval) -> (at: ContinuousClock.Instant, end: TimeInterval) {
        (origin + .milliseconds(ms), end)
    }

    func testABufferFillingFasterThanItPlaysMayStartEarly() {
        // 1.5 s of audio arrived in 0.5 s.
        XCTAssertTrue(PlaybackDeck.fillsFasterThanPlayback(from: reading(after: 0, end: 0.2), to: reading(after: 500, end: 1.7), rate: 1))
    }

    func testABufferFillingSlowerThanItPlaysWaits() {
        // 0.3 s of audio in 0.5 s: started now, it would run dry within a second.
        XCTAssertFalse(PlaybackDeck.fillsFasterThanPlayback(from: reading(after: 0, end: 0.4), to: reading(after: 500, end: 0.7), rate: 1))
    }

    func testTooShortAWindowIsNotEvidence() {
        XCTAssertFalse(PlaybackDeck.fillsFasterThanPlayback(from: reading(after: 0, end: 0), to: reading(after: 100, end: 5), rate: 1))
    }

    func testFasterSpeedsNeedFasterFills() {
        // Real time at 1×, too slow at 2×.
        let first = reading(after: 0, end: 0), last = reading(after: 1_000, end: 1.2)
        XCTAssertTrue(PlaybackDeck.fillsFasterThanPlayback(from: first, to: last, rate: 1))
        XCTAssertFalse(PlaybackDeck.fillsFasterThanPlayback(from: first, to: last, rate: 2))
    }
}
