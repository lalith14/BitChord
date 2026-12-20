import AudioCache
import AVFoundation

extension AudioPlayerEngine {
    /// Why the playing track can't be read for a one-off analysis right now.
    public enum AnalysisWait: Sendable {
        /// Nothing readable: no current item, or a remote playlist (HLS).
        case nothing
        /// A stream not yet whole on disk. Reading it now would make the cache fetch bytes far
        /// ahead of the player, out of order, while the player is still filling it: build 34 did
        /// that and a song went silent and raced ahead at 8×.
        case streamStillLoading
    }

    /// The playing track as an asset for a one-off read, such as ``SpectralCheck``, with the id of
    /// the item it belongs to. A file gets an asset of its own; a stream only once every byte of it
    /// is on disk, so the read never asks the network for anything. (From tcvrf1266-cell's fork.)
    public func currentAssetForAnalysis() async -> Result<(itemID: String, asset: AVURLAsset), AnalysisWait> {
        guard let entry = active.current, entry.item.id == currentItem?.id, !entry.asset.isStreamingPlaylist else {
            return .failure(.nothing)
        }
        if let file = entry.item.fileURL { return .success((entry.item.id, AVURLAsset(url: file))) }
        let itemID = entry.item.id, asset = entry.asset
        guard await AudioStreamCache.isWhole(asset) else { return .failure(.streamStillLoading) }
        guard active.current?.item.id == itemID else { return .failure(.nothing) }
        return .success((itemID, asset))
    }
}
