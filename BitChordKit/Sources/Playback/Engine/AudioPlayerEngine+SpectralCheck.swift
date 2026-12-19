import AVFoundation

extension AudioPlayerEngine {
    /// The playing track as an asset for a one-off read, such as ``SpectralCheck``, with the id of
    /// the item it belongs to. A file gets an asset of its own so the read never contends with the
    /// player's; a stream reads through the same cache the player fills. Nil for a remote playlist
    /// (HLS), which has no samples to read this way. (From tcvrf1266-cell's BitChord-iOS fork.)
    public func currentAssetForAnalysis() -> (itemID: String, asset: AVURLAsset)? {
        guard let entry = active.current, entry.item.id == currentItem?.id, !entry.asset.isStreamingPlaylist else { return nil }
        return (entry.item.id, entry.item.fileURL.map { AVURLAsset(url: $0) } ?? entry.asset)
    }
}
