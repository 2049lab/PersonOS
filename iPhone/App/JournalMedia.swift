import AVFoundation
import ImageIO
import QuickLook
import SwiftUI

/// Resolve media from the unlocked library. Never fetch URLs found in notes or use a cloud thumbnail.
struct JournalMedia: View {
    let note: HandNote
    let attachment: JournalAttachment
    @Environment(PhoneSession.self) private var session
    @Environment(\.scenePhase) private var phase
    @State private var thumbnail: CGImage?
    @State private var preview: URL?
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button(action: inspect) {
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable().scaledToFill().frame(width: 116, height: 116)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay {
                            if attachment.kind == .video {
                                Image(systemName: "play.circle.fill").font(.largeTitle)
                                    .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.5))
                            }
                        }
                } else {
                    HStack(spacing: 12) {
                        Image(systemName: icon).font(.title3)
                        Text(verbatim: attachment.name).font(.callout).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.size), countStyle: .file))
                            .foregroundStyle(.secondary).font(.subheadline)
                    }
                    .padding(13).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("预览附件 " + attachment.name)
            if let issue { Text(verbatim: issue).font(.callout).foregroundStyle(.secondary) }
        }
        .task(id: attachment.id) {
            guard attachment.kind == .image || attachment.kind == .video else { return }
            do {
                let url = try session.attachmentURL(note)
                let value = await Self.thumbnail(at: url, video: attachment.kind == .video)
                guard !Task.isCancelled, !session.closed else { return }
                thumbnail = value
            } catch { issue = "无法载入本机附件。" }
        }
        .quickLookPreview($preview)
        .onChange(of: phase) { _, next in if next == .background { preview = nil } }
    }

    private var icon: String {
        switch attachment.kind {
        case .file: "doc"
        case .audio: "play.circle.fill"
        case .image: "photo"
        case .video: "film"
        }
    }

    private func inspect() {
        do {
            let file = try session.attachmentURL(note)
            guard QLPreviewController.canPreview(file as NSURL) else {
                issue = "系统不支持预览此文件。"
                return
            }
            preview = file
            issue = nil
        } catch { issue = "无法打开本机附件。" }
    }

    private nonisolated static func thumbnail(at url: URL, video: Bool) async -> CGImage? {
        if video {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 440, height: 440)
            return try? await generator.image(at: .zero).image
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 440,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
