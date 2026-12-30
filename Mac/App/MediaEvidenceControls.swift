import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

extension LocalStore {
    func mediaKinds(_ capture: Capture) throws -> Set<String>? {
        guard let item = capture.itemID, let version = capture.itemVersion else { return nil }
        return try archive().mediaKinds(id: capture.id, item: item, version: version)
    }

    func editMedia(_ edit: MediaEdit, on capture: Capture) throws -> Event {
        Event(try archive().editMedia(edit, on: capture))
    }
}

/// An explicit selection belongs to just this version. No directory scan or transcription service.
@MainActor
struct MediaEvidenceControls: View {
    let model: PersonModel
    let event: Event
    @State private var kinds: Set<String>?
    @State private var busy = false
    @State private var failure = ""
    @State private var removal: String?

    private var options: [String] { event.kind == .audio ? ["speech"] : ["description", "ocr"] }

    private func name(_ kind: String) -> String {
        switch kind {
        case "speech": MediaCopy.text("转写", "Transcript")
        case "description": MediaCopy.text("图片描述", "Description")
        default: MediaCopy.text("画面文字", "Image text")
        }
    }

    private func action(_ kind: String, removing: Bool = false) -> String {
        let replace = kinds?.contains(kind) == true
        let verb = removing ? MediaCopy.text("移除", "Remove") :
            (replace ? MediaCopy.text("替换", "Replace") : MediaCopy.text("添加", "Add"))
        return verb + (MediaCopy.english ? " " : "") + name(kind)
    }

    private func status(_ kinds: Set<String>) -> String {
        let names = options.filter(kinds.contains).map(name)
        if !names.isEmpty { return MediaCopy.text("已附加", "Attached") + " · " + names.joined(separator: " · ") }
        return event.kind == .audio ? MediaCopy.text("暂无转写", "No transcript")
                                    : MediaCopy.text("未附加文字", "No attached text")
    }

    var body: some View {
        if let capture = event.capture {
            VStack(alignment: .leading, spacing: 6) {
                if let kinds {
                    if event.isImage {
                        PhotoRecognitionControls(model: model, capture: capture)
                            .id(capture.id + "-" + String(capture.itemVersion ?? 0))
                    }
                    Text(status(kinds)).foregroundStyle(Color.muted)
                    Menu(MediaCopy.text("本机文字", "Local text")) {
                        ForEach(options, id: \.self) { kind in
                            Button(action(kind) + "…") {
                                select(kind, capture: capture)
                            }
                            if kinds.contains(kind) {
                                Button(action(kind, removing: true), role: .destructive) { removal = kind }
                            }
                        }
                    }.fixedSize().disabled(busy)
                }
            }
            .font(.posMeta)
            .task(id: capture.itemVersion) {
                kinds = nil
                let current = try? await model.local.mediaKinds(capture)
                if !Task.isCancelled { kinds = current }
            }
            .confirmationDialog(MediaCopy.text("移除所选文字？原文件会保留。", "Remove the attached text? The original file will be kept."), isPresented: Binding(
                get: { removal != nil }, set: { if !$0 { removal = nil } }
            ), titleVisibility: .visible, presenting: removal) { kind in
                Button(action(kind, removing: true), role: .destructive) {
                    save(kind, from: nil, capture: capture)
                }
                Button(MediaCopy.text("取消", "Cancel"), role: .cancel) {}
            }
            .alert(MediaCopy.text("无法更新原件文字", "Couldn’t update the attached text"), isPresented: Binding(
                get: { !failure.isEmpty }, set: { if !$0 { failure = "" } }
            )) { Button(MediaCopy.text("好", "OK")) { failure = "" } } message: { Text(failure) }
        }
    }

    private func select(_ kind: String, capture: Capture) {
        let picker = NSOpenPanel()
        let audio = kind == "speech"
        picker.message = audio
            ? MediaCopy.text("选取这段录音的 SRT、VTT 或 TXT 转写。仅在这台 Mac 上保存。",
                             "Choose an SRT, VTT or TXT transcript for this recording. It stays on this Mac.")
            : MediaCopy.text("选取这张图片的 UTF-8 TXT 文件。仅在这台 Mac 上保存。",
                             "Choose a UTF-8 TXT file for this image. It stays on this Mac.")
        picker.prompt = action(kind)
        picker.allowedContentTypes = (audio ? ["srt", "vtt", "txt"] : ["txt"]).compactMap { UTType(filenameExtension: $0) }
        guard picker.runModal() == .OK, let file = picker.url else { return }
        guard ImportChoice.files.allowsSelection(file) else {
            failure = MediaCopy.text("请选择可读取的本机文字文件。", "Choose a readable local text file.")
            return
        }
        save(kind, from: file, capture: capture)
    }

    private func save(_ kind: String, from file: URL?, capture: Capture) {
        busy = true
        Task {
            defer { busy = false }
            do {
                var edit = MediaEdit(kind: kind, clear: true)
                if let file {
                    var duration = capture.duration
                    if event.kind == .audio, let url = event.url {
                        let asset = playbackAsset(url, mime: capture.mimeType)
                        if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 {
                            duration = seconds
                        }
                    }
                    edit = try await Task.detached(priority: .userInitiated) { [duration] in
                        try MediaEdit.read(file, kind: kind, duration: duration)
                    }.value
                }
                guard model.detail?.id == capture.id, model.detail?.capture?.itemVersion == capture.itemVersion else { return }
                let updated = try await model.local.editMedia(edit, on: capture)
                if updated.isImage { _ = try? await model.local.scanPhoto(updated.id) }
                if model.detail?.id == capture.id, model.detail?.capture?.itemVersion == capture.itemVersion {
                    model.detail = updated
                }
                model.reload()
            } catch { failure = error.localizedDescription }
        }
    }
}

@MainActor
private struct PhotoRecognitionControls: View {
    let model: PersonModel
    let capture: Capture
    @State private var status: String?
    @State private var running: Task<Void, Never>?
    @State private var progress = 0
    @State private var message = ""

    private var label: String {
        switch status {
        case "ocr": MediaCopy.text("已识别画面文字", "Image text recognized")
        case "noText": MediaCopy.text("未识别到文字", "No text detected")
        case "failed": MediaCopy.text("文字识别失败", "Text recognition failed")
        case "missing": MediaCopy.text("原图不可用", "Image unavailable")
        default: MediaCopy.text("尚未识别", "Not analyzed yet")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if running == nil {
                Text(label).foregroundStyle(Color.muted)
                Menu(MediaCopy.text("本机识别", "On-device recognition")) {
                    Button(MediaCopy.text("识别这张图片", "Analyze this image")) { start(batch: false) }
                    Button(MediaCopy.text("补全未识别的导入图片", "Index remaining imported images")) { start(batch: true) }
                }.fixedSize()
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(MediaCopy.text("已处理", "Processed") + " " + String(progress)).monospacedDigit()
                    Button(MediaCopy.text("停止", "Stop")) { running?.cancel() }.foregroundStyle(Color.iris)
                }
            }
            if !message.isEmpty { Text(message).foregroundStyle(Color.muted) }
        }
        .task { status = try? await model.local.photoRecognitionStatus(capture) }
        .onDisappear { running?.cancel() }
    }

    private func start(batch: Bool) {
        guard running == nil else { return }
        progress = 0
        message = ""
        running = Task {
            defer { running = nil }
            do {
                if batch {
                    while !Task.isCancelled {
                        let scanned = try await model.local.scanPhotoPage(limit: 4)
                        progress += scanned
                        if scanned == 0 { break }
                    }
                } else if try await model.local.scanPhoto(capture.id, force: true) {
                    progress = 1
                }
                try Task.checkCancellation()
                message = progress == 0 ? MediaCopy.text("没有待处理图片", "No images pending")
                                         : MediaCopy.text("已处理", "Processed") + " " + String(progress)
            } catch is CancellationError {
                message = MediaCopy.text("已停止，保留已完成的结果", "Stopped. Completed results were kept.")
            } catch {
                message = MediaCopy.text("暂时无法识别，请重试", "Couldn’t analyze images. Try again.")
            }
            status = try? await model.local.photoRecognitionStatus(capture)
            if !Task.isCancelled, model.showingSearch, model.appLock == nil || model.canPresent { model.lookup() }
        }
    }
}
