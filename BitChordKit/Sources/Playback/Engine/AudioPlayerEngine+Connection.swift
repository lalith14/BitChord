import BitChordCore
import Foundation

/// A song waiting for the phone's connection (see ``AudioPlayerEngine/holdForConnection(_:at:error:)``).
struct ConnectionHold {
    let itemID: String
    let since: ContinuousClock.Instant
    /// How many times it has failed since the wait began.
    var tries = 0

    /// Seconds before the next try, by how many have failed. The connection coming back cuts any of
    /// them short.
    static let waits: [TimeInterval] = [1, 2, 5, 10, 15, 30]
    /// How long a song waits with no connection at all, and with one that brings nothing: a tunnel
    /// often leaves the phone thinking it still has a signal.
    static let longestOffline: Duration = .seconds(10 * 60)
    static let longestOnline: Duration = .seconds(2 * 60)

    var nextWait: TimeInterval { Self.waits[min(max(tries, 1), Self.waits.count) - 1] }
}

extension AudioPlayerEngine {
    /// Whether the current song is waiting for the connection, and how many tries have failed.
    public var connectionWaitTries: Int {
        guard let hold = connectionHold, hold.itemID == currentItem?.id else { return 0 }
        return hold.tries
    }

    /// Keeps `item` where it is until the connection is back, instead of spending its retries on a
    /// phone with no signal. Two retries went in under a second, then the song was skipped, and so
    /// was the next: four songs into a tunnel the music stopped for good, with nothing to start it
    /// again on the other side.
    ///
    /// True when the failure is dealt with here. A file on the phone, a verdict about the song and a
    /// fault in the audio itself aren't the connection's, and go the ordinary way.
    func holdForConnection(_ item: PlayableItem, at position: TimeInterval, error: Error) -> Bool {
        let offline = isOffline()
        guard item.fileURL == nil, RecoveryLedger.permanentVerdict(in: error) == nil,
              RecoveryLedger.isConnectionLoss(error) || (offline && !RecoveryLedger.isAudioFault(error)) else { return false }
        var hold = connectionHold.flatMap { $0.itemID == item.id ? $0 : nil } ?? ConnectionHold(itemID: item.id, since: .now)
        let waited = ContinuousClock.now - hold.since
        if waited >= (offline ? ConnectionHold.longestOffline : ConnectionHold.longestOnline) {
            connectionHold = nil
            PlaybackLog.warning("'\(item.title)' waited \(Self.clock(TimeInterval(waited.components.seconds))) for the connection"
                + (offline ? "; stopping there, and play starts it again" : ", which brings nothing; giving up on this song"), about: item.trackID)
            guard offline else { return false }
            parkWithoutConnection(item)
            return true
        }
        hold.tries += 1
        connectionHold = hold
        let wait = hold.nextWait
        PlaybackLog.info("'\(item.title)' waits at \(Self.clock(position)) for the connection "
            + (offline ? "(the phone has none)" : "(it brings nothing)") + ", try \(hold.tries); looking again in \(Int(wait)) s", about: item.trackID)
        cancelSwap()
        loadGeneration += 1
        loadTask?.cancel()
        preloadTask?.cancel()
        // The failed copy's clock is no use now; `position` keeps the place.
        active.clear()
        self.position = position
        isLoadingItem = true
        let failure = PlaybackError(itemID: item.id, message: "No internet connection", attempt: hold.tries, willRetry: true)
        lastError = failure
        delegate?.audioPlayerEngine(self, didFail: failure, willRetry: true)
        updatePlayingState()
        // As a load: skipping on, which opens another item, cancels this.
        loadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            while !Task.isCancelled {
                guard let self else { return }
                // Nothing to ask while the phone says it has no connection; it tells us when that changes.
                guard self.isOffline(), self.playWhenReady, let hold = self.connectionHold,
                      ContinuousClock.now - hold.since < ConnectionHold.longestOffline else {
                    self.reopenHeld()
                    return
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
        return true
    }

    /// The phone has a connection again, or moved to another: a song waiting for one is tried now.
    public func connectionCameBack() {
        guard connectionHold != nil, isLoadingItem, active.current == nil else {
            // Nothing is waiting, but the next song may have failed to open ahead without a connection.
            preloadUpcoming()
            return
        }
        // Its next waits start short again: this is a new connection.
        connectionHold?.tries = 0
        PlaybackLog.info("the connection is back; trying the waiting song now", about: currentItem?.trackID)
        loadTask?.cancel()
        reopenHeld()
    }

    private func reopenHeld() {
        guard let hold = connectionHold, let item = currentItem, item.id == hold.itemID, active.current == nil else { return }
        guard playWhenReady else {
            // Paused meanwhile: play opens it again where it stopped.
            connectionHold = nil
            lastError = nil
            isLoadingItem = false
            updatePlayingState()
            return
        }
        // The phone slept through the wait: music starting by itself much later would be a surprise.
        guard ContinuousClock.now - hold.since < ConnectionHold.longestOffline else {
            connectionHold = nil
            parkWithoutConnection(item)
            return
        }
        // Claimed before reopening, as a retry does.
        recovery.retryingItemID = item.id
        openItem(item, at: position, reason: nil)
    }

    /// Stops on `item` with the reason showing. The next song would fail the same way.
    private func parkWithoutConnection(_ item: PlayableItem) {
        loadGeneration += 1
        active.clear()
        isLoadingItem = false
        var failure = PlaybackError(itemID: item.id, message: "No internet connection", willRetry: false)
        failure.sourcesExhausted = true
        lastError = failure
        delegate?.audioPlayerEngine(self, didFail: failure, willRetry: false)
        updatePlayingState()
        pause()
    }

    /// The song that waited is playing.
    func noteConnectionHoldOver() {
        guard let hold = connectionHold else { return }
        connectionHold = nil
        guard hold.itemID == currentItem?.id else { return }
        let waited = ContinuousClock.now - hold.since
        PlaybackLog.info("the waiting song plays again after \(Self.clock(TimeInterval(waited.components.seconds))) without a connection",
                         about: currentItem?.trackID)
    }
}
