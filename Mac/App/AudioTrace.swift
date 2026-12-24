import AVFoundation
import SwiftUI

struct AudioTrace: View {
    let file: URL
    let mime: String?
    @State private var duration: String?
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "waveform").foregroundStyle(POS.posMarkerAudio)
            if let duration { Text(duration).monospacedDigit() }
        }.font(.posMeta).foregroundStyle(Color.muted)
            .task(id: file) {
                if let seconds = try? await playbackAsset(file, mime: mime).load(.duration).seconds, seconds.isFinite,
                    seconds >= 0
                {
                    duration = String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
                }
            }
    }
}
