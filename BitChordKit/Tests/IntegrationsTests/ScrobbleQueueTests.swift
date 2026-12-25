import BitChordTestSupport
import XCTest
@testable import Integrations

final class ScrobbleQueueTests: XCTestCase {
    private func pending(_ title: String, at timestamp: Int64) -> PendingScrobble {
        PendingScrobble(service: .listenBrainz, artist: "Artist", title: title, timestamp: timestamp)
    }

    /// The queue takes new plays while a send is awaited. One added then must still be there after.
    func testAPlayQueuedDuringASendIsKept() async throws {
        let queue = ScrobbleQueue(fileURL: try makeTemporaryDirectory().appendingPathComponent("queue.json"))
        await queue.enqueue(pending("sent", at: 1))
        let stub = URLProtocolStub()
        let asked = expectation(description: "the send is under way")
        let release = DispatchSemaphore(value: 0)
        stub.register(matching: { _ in true }) { _ in
            asked.fulfill()
            _ = release.wait(timeout: .now() + 5)
            return .json("{\"status\":\"ok\"}")
        }
        let client = ListenBrainzClient(session: stub.makeSession())
        let flush = Task { await queue.flush(listenBrainz: client, listenBrainzToken: "token", canSendListenBrainz: true) }
        await fulfillment(of: [asked], timeout: 5)
        await queue.enqueue(pending("added meanwhile", at: 2))
        release.signal()
        let sent = await flush.value
        XCTAssertEqual(sent, 1)
        let left = await queue.pendingCount()
        XCTAssertEqual(left, 1, "the play queued during the send is still waiting")
    }
}
