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
        case "speech": String(localized: "转写")
        case "description": String(localized: "图片描述")
        default: String(localized: "画面文字")
        }
    }

    private func action(_ kind: String, removing: Bool = false) -> String {
        let replace = kinds?.contains(kind) == true
        let verb = removing ? String(localized: "移除") :
            (replace ? String(localized: "替换") : String(localized: "添加"))
        return verb + (MediaCopy.english ? " " : "") + name(kind)
    }

    private func status(_ kinds: Set<String>) -> String {
        let names = options.filter(kinds.contains).map(name)
        if !names.isEmpty { return String(localized: "已附加") + " · " + names.joined(separator: " · ") }
        return event.kind == .audio ? String(localized: "暂无转写")
                                    : String(localized: "未附加文字")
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
                    Menu(String(localized: "本机文字")) {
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
            .confirmationDialog(String(localized: "移除所选文字？原文件会保留。"), isPresented: Binding(
                get: { removal != nil }, set: { if !$0 { removal = nil } }
            ), titleVisibility: .visible, presenting: removal) { kind in
                Button(String(localized: "移除\(name(kind))"), role: .destructive) {
                    save(kind, from: nil, capture: capture)
                }
                Button(String(localized: "取消"), role: .cancel) {}
            }
            .alert(String(localized: "无法更新原件文字"), isPresented: Binding(
                get: { !failure.isEmpty }, set: { if !$0 { failure = "" } }
            )) { Button(String(localized: "好")) { failure = "" } } message: { Text(failure) }
        }
    }

    private func select(_ kind: String, capture: Capture) {
        let picker = NSOpenPanel()
        let audio = kind == "speech"
        picker.message = audio ? String(localized: "选取这段录音的 SRT、VTT 或 TXT 转写。仅在这台 Mac 上保存。")
                              : String(localized: "选取这张图片的\(name(kind))（UTF-8 TXT）。仅在这台 Mac 上保存。")
        picker.prompt = kinds?.contains(kind) == true ? String(localized: "替换\(name(kind))") : String(localized: "添加\(name(kind))")
        picker.allowedContentTypes = (audio ? ["srt", "vtt", "txt"] : ["txt"]).compactMap { UTType(filenameExtension: $0) }
        guard picker.runModal() == .OK, let file = picker.url else { return }
        guard ImportChoice.files.allowsSelection(file) else { failure = String(localized: "请选择可读取的本机文字文件。"); return }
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
            } catch { failure = ImportMessages.display(error.localizedDescription) }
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
        case "ocr": String(localized: "已识别画面文字")
        case "noText": String(localized: "未识别到文字")
        case "failed": String(localized: "文字识别失败")
        case "missing": String(localized: "原图不可用")
        default: String(localized: "尚未识别")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if running == nil {
                Text(label).foregroundStyle(Color.muted)
                Menu(String(localized: "本机识别")) {
                    Button(String(localized: "识别这张图片")) { start(batch: false) }
                    Button(String(localized: "补全未识别的导入图片")) { start(batch: true) }
                }.fixedSize()
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(String(localized: "已处理") + " " + String(progress)).monospacedDigit()
                    Button(String(localized: "停止")) { running?.cancel() }.foregroundStyle(Color.iris)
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
                message = progress == 0 ? String(localized: "没有待处理图片")
                                         : String(localized: "已处理") + " " + String(progress)
            } catch is CancellationError {
                message = String(localized: "已停止，保留已完成的结果")
            } catch {
                message = String(localized: "暂时无法识别，请重试")
            }
            status = try? await model.local.photoRecognitionStatus(capture)
            if !Task.isCancelled, model.showingSearch, model.appLock == nil || model.canPresent { model.lookup() }
        }
    }
}
