import XCTest
import BitChordTestSupport
@testable import Sources

/// What is remembered about add-ons across launches: how long they asked to be left alone, and the
/// links they gave.
final class AddonMemoryTests: XCTestCase {
    private var suite = ""
    private var store: UserDefaults!

    override func setUp() {
        suite = "AddonMemoryTests.\(UUID().uuidString)"
        store = UserDefaults(suiteName: suite)
    }

    override func tearDown() { store.removePersistentDomain(forName: suite) }

    func testARestOutlivesTheAppAndIsMentionedOnce() {
        let until = Date().addingTimeInterval(3 * 3600)
        AddonRest(defaults: store).rest("a", until: until)

        let reopened = AddonRest(defaults: store)
        XCTAssertEqual(reopened.until("a")?.timeIntervalSince1970 ?? 0, until.timeIntervalSince1970, accuracy: 1)
        XCTAssertNil(reopened.until("b"), "the other account isn't resting")
        XCTAssertNotNil(reopened.takeCarriedOver("a"))
        XCTAssertNil(reopened.takeCarriedOver("a"), "said once")

        reopened.rest("a", until: nil)
        XCTAssertNil(AddonRest(defaults: store).until("a"), "Test lifts it for good")
    }

    func testARestIsOverWhenItSaidItWouldBe() {
        AddonRest(defaults: store).rest("a", until: Date().addingTimeInterval(60))
        XCTAssertNil(AddonRest(defaults: store, now: { Date().addingTimeInterval(61) }).until("a"))
    }

    func testTheAddressIsNeverInTheName() {
        XCTAssertFalse(AddonRest.name(source: "id", base: "https://host/secret").contains("secret"))
    }

    func testALosslessLinkIsKeptADayAndALesserOneAnHour() throws {
        let file = try makeTemporaryDirectory().appendingPathComponent("links.json")
        let links = AddonLinks(file: file)
        links.keep(AddonStream(url: "https://cdn.test/a.flac", format: "flac"), lossless: true, for: "a")
        links.keep(AddonStream(url: "https://cdn.test/b.mp3", format: "mp3"), lossless: false, for: "b")
        let written = expectation(description: "written")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { written.fulfill() }
        wait(for: [written], timeout: 5)

        XCTAssertEqual(AddonLinks(file: file).link(for: "a")?.stream.url, "https://cdn.test/a.flac")
        XCTAssertEqual(AddonLinks(file: file).link(for: "a")?.stream.format, "flac")
        let later = AddonLinks(file: file, now: { Date().addingTimeInterval(2 * 3600) })
        XCTAssertNotNil(later.link(for: "a"))
        XCTAssertNil(later.link(for: "b"))
        XCTAssertNil(AddonLinks(file: file, now: { Date().addingTimeInterval(25 * 3600) }).link(for: "a"))

        links.drop(link: URL(string: "https://cdn.test/a.flac")!)
        XCTAssertNil(links.link(for: "a"), "it wouldn't play")
        links.dropLesser()
        XCTAssertNil(links.link(for: "b"), "a better one was asked for")
    }

    /// A signed link isn't used past the time it states itself.
    func testALinkThatSaysWhenItEndsIsNotKeptPastIt() {
        let ends = Date().addingTimeInterval(4 * 3600)
        let url = "https://cdn.test/a.flac?exp=\(Int(ends.timeIntervalSince1970))&sig=x"
        XCTAssertNil(AddonLinks.statedEnd("https://cdn.test/a.flac"))
        final class Clock: @unchecked Sendable { var at = Date() }
        let clock = Clock()
        let links = AddonLinks(file: nil, now: { clock.at })
        links.keep(AddonStream(url: url, format: "flac"), lossless: true, for: "a")
        XCTAssertNotNil(links.link(for: "a"))
        clock.at = Date().addingTimeInterval(5 * 3600)
        XCTAssertNil(links.link(for: "a"))
    }

    func testMuzoIsAskedForASongOnceADay() {
        final class Clock: @unchecked Sendable { var at = Date() }
        let clock = Clock()
        let refetch = MuzoRefetch(defaults: nil, now: { clock.at })
        XCTAssertTrue(refetch.claim("W0g_9OGdH-o"))
        XCTAssertFalse(refetch.claim("W0g_9OGdH-o"))
        clock.at = clock.at.addingTimeInterval(25 * 3600)
        XCTAssertTrue(refetch.claim("W0g_9OGdH-o"))
        XCTAssertTrue(MuzoRefetch.isMuzo(SourceConfig(kind: .addon, baseUrl: "https://data.kouzu.in/addon/key")))
        XCTAssertFalse(MuzoRefetch.isMuzo(SourceConfig(kind: .addon, baseUrl: "https://notkouzu.in/addon/key")))
        XCTAssertFalse(MuzoRefetch.isVideoId("../../etc"))
    }

    func testAnErrorsReasonCarriesNoAddress() {
        XCTAssertEqual(AddonClient.words(in: Data(#"{"error":"No FLAC yet, see https://a.test/key"}"#.utf8)), "No FLAC yet, see")
        XCTAssertNil(AddonClient.words(in: Data("<html>".utf8)))
    }
}
