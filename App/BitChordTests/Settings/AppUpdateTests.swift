import XCTest
@testable import BitChord

@MainActor
final class AppUpdateTests: XCTestCase {
    func testTagsAreReadAsTheReleaseWorkflowWritesThem() {
        XCTAssertEqual(ReleaseVersion(tag: "lalith-1.8.0-47-bbdb3b4"), ReleaseVersion(number: "1.8.0", build: 47))
        XCTAssertEqual(ReleaseVersion(tag: "lalith-1.8.0-47-bbdb3b4").description, "1.8.0 (47)")
        XCTAssertEqual(ReleaseVersion(tag: "v1.8.1"), ReleaseVersion(number: "1.8.1", build: nil))
        XCTAssertEqual(ReleaseVersion(tag: "v1.8.0-beta2").number, "1.8.0-beta2")
    }

    /// Every build here has the original's version number, so the build decides.
    func testANewerBuildOfTheSameVersionIsAnUpdate() {
        let updates = AppUpdateService.shared
        let installed = ReleaseVersion(number: "1.8.0", build: 46)
        func isUpdate(_ tag: String) -> Bool { updates.isNewer(ReleaseVersion(tag: tag), than: installed) }
        XCTAssertTrue(isUpdate("lalith-1.8.0-47-bbdb3b4"))
        XCTAssertFalse(isUpdate("lalith-1.8.0-46-ab2b614"))
        XCTAssertFalse(isUpdate("lalith-1.8.0-45-c248d02"))
        XCTAssertTrue(isUpdate("lalith-1.9.0-1-abcdef0"))
        XCTAssertFalse(isUpdate("lalith-1.7.9-99-abcdef0"))
    }

    func testUpdatesComeFromThisAppsOwnReleases() {
        XCTAssertTrue(AppUpdateService.shared.apiURL.contains("/\(AppUpdateService.repository)/"))
        XCTAssertFalse(AppUpdateService.repository.lowercased().hasPrefix("k007-k/"))
    }

    /// The body `publish-ipa.yml` writes: the changes are listed, the install steps left out.
    func testTheReleaseWorkflowsNotesAreListed() {
        let notes = UpdateReleaseNotes("""
        ### What's new

        - Dragging the scrubber while a song loads works
        - Lyrics open faster

        ### Install

        Version 1.8.0 (48), the same number as the original BitChord 1.8.0.

        In Feather, sign it with the same certificate as your installed BitChord.

        <!-- built-from: 0123456789012345678901234567890123456789 -->
        """)
        XCTAssertEqual(notes.highlights, ["Dragging the scrubber while a song loads works", "Lyrics open faster"])
        XCTAssertFalse(notes.hasMore)
        XCTAssertTrue(notes.warnings.isEmpty)
    }
}
