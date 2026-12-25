import XCTest
@testable import Lyrics

/// Anyone can add an entry to LRCLIB, so a `lyricsfile` may hold any number at all.
final class LyricsfileTimeTests: XCTestCase {
    private func parse(start: String, word: String = "1100") -> [LyricLine]? {
        LyricsfileFormat.parse("""
        lines:
          - text: "first"
            start_ms: 1000
            end_ms: 2000
            words:
              - text: "first"
                start_ms: \(word)
          - text: "second"
            start_ms: \(start)
        """)
    }

    func testATimeNoSongCouldHoldIsNoTime() {
        for damaged in ["1e30", "9223372036854775807", "-9223372036854775808", "99999999999999999999", "inf", "nan", "1e400"] {
            XCTAssertEqual(parse(start: damaged)?.map(\.text), ["first"], damaged)
            XCTAssertEqual(parse(start: "3000", word: damaged)?.map(\.text), ["first", "second"], damaged)
        }
    }

    func testOrdinaryTimesAreRead() {
        XCTAssertEqual(parse(start: "3000")?.map(\.timeMs), [1000, 3000])
        XCTAssertEqual(parse(start: "3000.7")?.map(\.timeMs), [1000, 3000])
    }
}
