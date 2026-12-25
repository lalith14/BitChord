import BitChordCore
import Foundation

/// Likes, dislikes and un-likes YouTube couldn't be told about because there was no connection, kept
/// until there is one. The heart had already changed on the phone, so nothing said YouTube never got it.
///
/// Kept in `UserDefaults`, so closing the app doesn't lose them, with the account they were made as:
/// one made on another account waits for that account. Only the last word on a song is kept.
@MainActor
final class PendingLikes {
    struct Entry: Codable, Equatable {
        var song: Song
        var status: LikeStatus
        /// ``YouTubeAccountManager/listenerKey`` when it was made.
        var account: String
        var at: Date
    }

    /// The account in use, or nil while nobody is signed in.
    var account: () -> String? = { nil }
    var isOnline: () -> Bool = { true }
    /// Tells YouTube. Throws when it couldn't be told.
    var deliver: @MainActor (Song, LikeStatus) async throws -> Void = { _, _ in }

    private(set) var entries: [Entry]
    private let defaults: UserDefaults?
    private var sending: Task<Void, Never>?

    static let key = "history.pendingLikes.v1"
    /// Far more than anyone rates in one stretch without a signal.
    static let most = 200
    /// Between two sends, so a batch doesn't land on YouTube all at once.
    static let gap: Duration = .milliseconds(500)

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        entries = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    /// Sends a rating now, or keeps it when the connection is what failed. Any other failure is thrown.
    func rate(_ song: Song, _ status: LikeStatus) async throws {
        // This is the last word on the song, whatever was waiting to be said.
        drop(song.videoId)
        guard let account = account() else { return }
        guard isOnline() else {
            keep(song, status, account)
            return
        }
        do {
            try await deliver(song, status)
        } catch where Self.isConnectionFault(error) {
            keep(song, status, account)
        }
    }

    /// Sends what is waiting for the account in use, one after another. Stops at the first that
    /// can't get through: the rest would fail the same way.
    func send() {
        guard sending == nil, isOnline(), let account = account(), entries.contains(where: { $0.account == account }) else { return }
        sending = Task { [weak self] in
            defer { self?.sending = nil }
            while let self, self.account() == account, let next = self.entries.first(where: { $0.account == account }) {
                do {
                    try await self.deliver(next.song, next.status)
                    TrackLog.i("History", "\(next.status) made at \(next.at.formatted(date: .omitted, time: .shortened)) without a connection "
                        + "sent to YouTube now", about: next.song.videoId)
                } catch where Self.isConnectionFault(error) || error is CancellationError {
                    TrackLog.i("History", "still no way to YouTube; \(self.entries.count) like(s) go on waiting", about: next.song.videoId)
                    return
                } catch {
                    // YouTube answered and said no: asking again would get the same.
                    TrackLog.w("History", "\(next.status) that waited for a connection was refused by YouTube", error: error, about: next.song.videoId)
                }
                // Changed again while it was being sent: the newer one stands and goes next.
                self.entries.removeAll { $0 == next }
                self.save()
                try? await Task.sleep(for: Self.gap)
            }
        }
    }

    /// After a relaunch: the hearts as they were left, though YouTube doesn't know yet.
    func showHearts(in likes: LikeState) {
        guard let account = account() else { return }
        for entry in entries where entry.account == account && likes.status(for: entry.song.videoId) == nil {
            likes.set(entry.status, for: entry.song.videoId)
        }
    }

    private func keep(_ song: Song, _ status: LikeStatus, _ account: String) {
        entries.removeAll { $0.song.videoId == song.videoId && $0.account == account }
        entries.append(Entry(song: song, status: status, account: account, at: Date()))
        if entries.count > Self.most { entries.removeFirst(entries.count - Self.most) }
        save()
        TrackLog.i("History", "\(status) kept to send later: no connection (\(entries.count) waiting)", about: song.videoId)
    }

    private func drop(_ videoId: String) {
        guard let account = account(), entries.contains(where: { $0.song.videoId == videoId && $0.account == account }) else { return }
        entries.removeAll { $0.song.videoId == videoId && $0.account == account }
        save()
    }

    private func save() {
        guard !entries.isEmpty, let data = try? JSONEncoder().encode(entries) else {
            defaults?.removeObject(forKey: Self.key)
            return
        }
        defaults?.set(data, forKey: Self.key)
    }

    static func isConnectionFault(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .timedOut, .dataNotAllowed, .internationalRoamingOff,
                .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed].contains(code)
    }
}
