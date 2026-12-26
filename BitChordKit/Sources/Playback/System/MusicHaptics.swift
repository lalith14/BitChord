// Connect the current audio rendition to Apple's Music Haptics without driving the vibration motor ourselves.
#if os(iOS)
import AudioCache
import AVFoundation
import BitChordCore
import MediaAccessibility
import Observation

@available(iOS 18.0, *)
@MainActor @Observable
public final class MusicHaptics {
    public enum Status: Equatable {
        case inactive, checking, unavailable, ready, playing
    }

    public private(set) var status: Status = .inactive
    public private(set) var isActive = false
    @ObservationIgnored private weak var entry: DeckEntry?
    @ObservationIgnored private var lookup: Task<Void, Never>?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var activation: NSObjectProtocol?
    @ObservationIgnored private var playback: NSCopying?
    @ObservationIgnored private let republish: () -> Void

    init(republish: @escaping () -> Void) {
        self.republish = republish
        activation = NotificationCenter.default.addObserver(
            forName: MAMusicHapticsManager.activeStatusDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        isActive = MAMusicHapticsManager.shared.isActive
    }

    deinit {
        lookup?.cancel()
        if let activation { NotificationCenter.default.removeObserver(activation) }
        if let playback { MAMusicHapticsManager.shared.removeStatusObserver(playback) }
    }

    private func refresh() {
        let active = MAMusicHapticsManager.shared.isActive
        guard active != isActive else { return }
        isActive = active
        observe(entry)
        republish()
    }

    /// Deck identity changes on a retry, quality upgrade or crossfade, even for the same queue slot.
    func update(_ current: DeckEntry?) -> String? {
        if entry !== current || (current == nil && status != .inactive) { observe(current) }
        return isActive ? current?.isrc : nil
    }

    private func observe(_ current: DeckEntry?) {
        revision &+= 1
        lookup?.cancel()
        lookup = nil
        if let playback {
            MAMusicHapticsManager.shared.removeStatusObserver(playback)
            self.playback = nil
        }
        entry = current
        guard isActive, let current else {
            status = .inactive
            return
        }
        status = .checking
        let generation = revision
        let asset = current.asset
        let declared = current.isrc
        if let declared { listen(for: declared, generation: generation) }
        lookup = Task { [weak self] in
            var code = declared
            if code == nil {
                if asset.url.isFileURL {
                    code = await Self.localCode(asset)
                } else {
                    code = await AudioStreamCache.recordingCode(of: asset)
                }
            }
            guard !Task.isCancelled, self?.revision == generation, let entry = self?.entry else { return }
            guard let code = ResolvedStream.recordingCode(code) else {
                self?.status = .unavailable
                return
            }
            if entry.isrc != code {
                self?.listen(for: code, generation: generation)
                entry.isrc = code
                self?.republish()
            }
            let available = await MAMusicHapticsManager.shared.isHapticTrackAvailable(forMediaMatching: code)
            guard !Task.isCancelled, self?.revision == generation, self?.status == .checking else { return }
            self?.status = available ? .ready : .unavailable
        }
    }

    private func listen(for code: String, generation: Int) {
        playback = MAMusicHapticsManager.shared.addStatusObserver { [weak self] recording, playing in
            guard recording == code else { return }
            Task { @MainActor in
                guard let self, self.revision == generation else { return }
                if playing { self.status = .playing }
                else if self.status == .playing { self.status = .ready }
            }
        }
    }

    private static func localCode(_ asset: AVURLAsset) async -> String? {
        do {
            for tag in try await asset.load(.metadata) {
                try Task.checkCancellation()
                let key = (tag.key as? String)?.uppercased()
                guard tag.identifier == .id3MetadataInternationalStandardRecordingCode ||
                      key == "ISRC" || key == "TSRC" else { continue }
                if let code = ResolvedStream.recordingCode(try await tag.load(.stringValue)) { return code }
            }
        } catch is CancellationError {
            return nil
        } catch {
            TrackLog.d("MusicHaptics", "Recording metadata unavailable (\((error as NSError).code))")
        }
        return nil
    }
}
#endif
