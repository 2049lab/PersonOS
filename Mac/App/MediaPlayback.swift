import AVFoundation

/// Use the identical asset and playback clock for seeking from search and from the original.
@MainActor
enum MediaPlayback {
    static func player(_ asset: AVURLAsset, start: Double?) async -> AVPlayer {
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        if let start, start.isFinite, start >= 0, let duration = try? await asset.load(.duration).seconds,
           duration.isFinite, start < duration, !Task.isCancelled {
            await player.seek(to: CMTime(seconds: start, preferredTimescale: 1000),
                              toleranceBefore: .zero, toleranceAfter: .zero)
        }
        return player
    }
}
