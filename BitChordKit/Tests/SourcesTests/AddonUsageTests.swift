import XCTest
@testable import Sources

final class AddonUsageTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "addon-usage-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    func testSongsAndSearchesAreCountedPerAddOnAndSurviveARelaunch() {
        let store = defaults()
        let usage = AddonUsage(defaults: store)
        usage.note("/stream/abc", source: "one")
        usage.note("/stream/def", source: "one")
        usage.note("/search", source: "one")
        usage.note("/manifest.json", source: "one")
        usage.note("/search", source: "two")

        let again = AddonUsage(defaults: store)
        XCTAssertEqual(again.count(of: "one"), .init(songs: 2, searches: 1))
        XCTAssertEqual(again.count(of: "two"), .init(songs: 0, searches: 1))
    }

    /// The day turns at 00:00 UTC, 11:00 am in Melbourne's summer, when the limit starts over.
    func testTheCountStartsOverAtMidnightUTC() {
        let clock = LockedBox<Date>(Date(timeIntervalSince1970: 86_399))
        let usage = AddonUsage(defaults: nil, now: { clock.value })
        usage.note("/stream/abc", source: "one")
        XCTAssertEqual(usage.count(of: "one").songs, 1)
        clock.value = Date(timeIntervalSince1970: 86_401)
        XCTAssertEqual(usage.count(of: "one").songs, 0)
        usage.note("/stream/abc", source: "one")
        XCTAssertEqual(usage.count(of: "one").songs, 1)
    }
}
