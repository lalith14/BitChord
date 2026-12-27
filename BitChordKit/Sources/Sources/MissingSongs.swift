import Foundation

/// Songs an add-on has just said it doesn't have, remembered for ``remembered`` so the same question
/// isn't paid for again: asked by id, it was then searched, asked for the very same id again, and once
/// more by the second look and by the backup account of the same add-on. On 2026-12-28 that spent
/// about 45 of Muzo Data's credits on 15 songs.
///
/// Filed under the add-on's server rather than the account, as both accounts see one catalogue.
/// Short, because a catalogue that is being filled may have the song a little later. In memory only.
final class MissingSongs: @unchecked Sendable {
    static let remembered: TimeInterval = 15 * 60
    static let most = 500

    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var said: [String: Date] = [:]

    init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    /// How many minutes ago the add-on said it doesn't have `key`, or nil when it may be asked.
    func minutesAgo(_ key: String) -> Int? {
        guard let at = lock.withLock({ said[key] }) else { return nil }
        let age = now().timeIntervalSince(at)
        return age >= 0 && age < Self.remembered ? Int(age / 60) : nil
    }

    func note(_ key: String) {
        let at = now()
        lock.withLock {
            if said.count >= Self.most { said = said.filter { at.timeIntervalSince($0.value) < Self.remembered } }
            if said.count >= Self.most { said.removeAll() }
            said[key] = at
        }
    }

    func forget(_ key: String) { lock.withLock { said[key] = nil } }

    /// The listener asked for a better copy: ask again now.
    func clear() { lock.withLock { said.removeAll() } }
}
