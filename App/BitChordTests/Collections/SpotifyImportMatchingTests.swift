import Canvas
import XCTest
@testable import BitChord

@MainActor
final class SpotifyImportMatchingTests: XCTestCase {
    /// A track nothing matched is saved as the first result, and said to be a guess.
    func testAGuessIsToldApartFromAMatch() async {
        let tracks = [SpotifyImportTrack(title: "Veridis Quo", artist: "Daft Punk"),
                      SpotifyImportTrack(title: "A Song Of Another Name", artist: "Somebody Else")]
        let found = await SpotifyTrackMatcher.resolveImportedTracks(tracks, language: nil, using: makeStubbedRepository()) { _, _ in }
        XCTAssertEqual(found.songs.count, 2)
        XCTAssertEqual(found.songs.first?.title, "Veridis Quo")
        XCTAssertEqual(found.unsure.map(\.track.title), ["A Song Of Another Name"])
        XCTAssertEqual(found.unsure.first?.saved, found.songs.last)
        XCTAssertTrue(found.unmatched.isEmpty)
    }
}
