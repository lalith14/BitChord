import BitChordCore
import XCTest
@testable import Sources

/// How long a song waits for lossless, and what the page says is left of an add-on's daily limit.
final class StartWaitTests: XCTestCase {
    private let start = ContinuousClock.now

    private func wait() -> StartWait { StartWait(since: start, base: .seconds(2)) }

    func testASourceThatHasntSaidItHasTheSongGetsTwoSeconds() {
        XCTAssertFalse(wait().isOver(soundOnItsWay: false, youTubeReady: true, now: start + .seconds(1.9)))
        XCTAssertTrue(wait().isOver(soundOnItsWay: false, youTubeReady: true, now: start + .seconds(2)))
    }

    func testOneWhoseSoundIsOnItsWayGetsFour() {
        XCTAssertFalse(wait().isOver(soundOnItsWay: true, youTubeReady: true, now: start + .seconds(3.9)))
        XCTAssertTrue(wait().isOver(soundOnItsWay: true, youTubeReady: true, now: start + .seconds(4)))
    }

    func testAnAnswerOnItsWayBackIsntMissedByAMoment() {
        let one = wait()
        XCTAssertFalse(one.isOver(soundOnItsWay: true, youTubeReady: true, now: start + .seconds(2.5)))
        XCTAssertFalse(one.isOver(soundOnItsWay: false, youTubeReady: true, now: start + .seconds(2.6)))
        XCTAssertTrue(one.isOver(soundOnItsWay: false, youTubeReady: true, now: start + .seconds(2.8)))
    }

    func testYouTubeIsntChosenBeforeItCanStart() {
        XCTAssertFalse(wait().isOver(soundOnItsWay: false, youTubeReady: false, now: start + .seconds(8)))
        XCTAssertTrue(wait().isOver(soundOnItsWay: false, youTubeReady: true, now: start + .seconds(8)))
        XCTAssertTrue(wait().isOver(soundOnItsWay: false, youTubeReady: false, now: start + .seconds(12)), "but not for ever")
    }

    func testCreditsAreKeptUntilTheirDayTurns() throws {
        let suite = "AddonCreditsTests.\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        // 28 December 2026, 08:34 UTC: 7:34 pm in Melbourne.
        let evening = Date(timeIntervalSince1970: 1_798_446_840)
        let midnight = AddonCredits.reset(after: evening)
        XCTAssertEqual(midnight.timeIntervalSince(evening), 15 * 3600 + 26 * 60, accuracy: 1)
        let muzo = SourceConfig(id: "main", kind: .addon, baseUrl: "https://data.kouzu.in/addon/x")
        let backup = SourceConfig(id: "backup", kind: .addon, baseUrl: "https://data.kouzu.in/addon/y")
        let other = SourceConfig(id: "other", kind: .addon, baseUrl: "https://addon.test")

        AddonCredits(defaults: store, now: { evening }).note(left: "88", limit: "100", for: "main")
        let reopened = AddonCredits(defaults: store, now: { evening.addingTimeInterval(60) })
        XCTAssertEqual(reopened.line(for: muzo), .left(88, of: 100, resets: midnight))
        XCTAssertEqual(reopened.line(for: backup), .notUsedYet)
        XCTAssertNil(reopened.line(for: other), "it never said it counts credits")
        XCTAssertEqual(AddonCredits(defaults: store, now: { midnight }).line(for: muzo), .notUsedYet)

        reopened.note(left: "0.5", limit: "100", for: "main")
        XCTAssertEqual(reopened.line(for: muzo), .usedUp(back: midnight), "less than a song costs")
    }
}
