@testable import BitChord
import BitChordCore
import XCTest

@MainActor
final class PendingLikesTests: XCTestCase {
    private let suite = "PendingLikesTests"
    private var store: UserDefaults { UserDefaults(suiteName: suite)! }
    private let song = Song(videoId: "dQw4w9WgXcQ", title: "Song", artist: "Artist")

    override func tearDown() async throws { UserDefaults.standard.removePersistentDomain(forName: suite) }

    private func likes(online: @escaping () -> Bool, account: String = "me", sent: @escaping (Song, LikeStatus) -> Void) -> PendingLikes {
        let likes = PendingLikes(defaults: store)
        likes.account = { account }
        likes.isOnline = online
        likes.deliver = { song, status in sent(song, status) }
        return likes
    }

    func testALikeMadeOfflineIsSentOnceThereIsAConnection() async throws {
        var online = false
        var sent: [LikeStatus] = []
        let first = likes(online: { online }) { _, status in sent.append(status) }
        try await first.rate(song, .like)
        try await first.rate(song, .dislike)
        XCTAssertEqual(first.entries.map(\.status), [.dislike], "only the last word on a song")
        XCTAssertTrue(sent.isEmpty)

        // The app was closed meanwhile.
        online = true
        let reopened = likes(online: { online }) { _, status in sent.append(status) }
        reopened.send()
        for _ in 0..<50 where !reopened.entries.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(sent, [.dislike])
        XCTAssertTrue(PendingLikes(defaults: store).entries.isEmpty)
    }

    func testAnotherAccountsLikesWait() async throws {
        try await likes(online: { false }, account: "one") { _, _ in }.rate(song, .like)
        let other = likes(online: { true }, account: "two") { _, _ in XCTFail("not this account's") }
        other.send()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(other.entries.count, 1)
    }

    func testHowTheLastRunEnded() {
        let now = Date()
        XCTAssertEqual(LastRun.ending(of: .init(build: "47", isOpen: true, isPlaying: true, closed: true, at: now)), .closed)
        XCTAssertEqual(LastRun.ending(of: .init(build: "47", isOpen: false, isPlaying: false, at: now)), .putAway)
        XCTAssertEqual(LastRun.ending(of: .init(build: "47", isOpen: false, isPlaying: true, at: now)), .stoppedByItself)
        XCTAssertEqual(LastRun.ending(of: .init(build: "47", isOpen: true, isPlaying: false, at: now)), .stoppedByItself)
    }
}
