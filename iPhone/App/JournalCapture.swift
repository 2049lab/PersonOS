import AVFoundation
import CoreTransferable
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The original stays in the draft until the owner saves the note. Only the system
/// pickers can supply an attachment. No library access or remote URL loading is needed.
struct JournalCapture: View {
    @Binding var draft: String
    let saved: () -> Void

    @Environment(PhoneSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var caret: TextSelection?
    @State private var photo: PhotosPickerItem?
    @State private var files = false
    @State private var selection: Selection?
    @State private var picked: PickedAttachment?
    @State private var issue: String?
    @State private var savedOnce = false

    private enum Selection: Equatable {
        case photo(PhotosPickerItem)
        case file(URL)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TextField("写点什么…", text: $draft, selection: $caret, axis: .vertical)
                        .focused($focused).font(.body).lineLimit(3...7)
                    TagKeyboard(paths: session.tagPaths, text: $draft, selection: $caret) { focused = true }
                        .buttonStyle(.plain)
                    if let picked {
                        preview(picked)
                    } else if selection != nil {
                        ProgressView("正在读取附件").frame(maxWidth: .infinity, minHeight: 72)
                    } else {
                        pickers
                    }
                    if let issue { Text(issue).font(.callout).foregroundStyle(.red) }
                    Text("附件仅存到此 iPhone，最多 \(JournalImport.maxBytes / 1_048_576) MB。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(22)
            }
            .scrollDismissesKeyboard(.interactively)
            .phonePage("添加附件")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", systemImage: "checkmark", action: save).disabled(picked == nil || savedOnce || session.closed)
                }
            }
            .fileImporter(isPresented: $files, allowedContentTypes: [.data]) { result in
                switch result {
                case .success(let url): selection = .file(url)
                case .failure: issue = "无法打开所选文件，请重新选择。"
                }
            }
            .onChange(of: photo) { _, item in
                if let item { selection = .photo(item) }
            }
            .task(id: selection) { await load() }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var pickers: some View {
        VStack(spacing: 0) {
            PhotosPicker(selection: $photo, matching: .any(of: [.images, .videos]),
                         preferredItemEncoding: .current) {
                pickerLabel("照片或视频", symbol: "photo.on.rectangle")
            }
            Divider()
            Button { focused = false; files = true } label: {
                pickerLabel("从文件选取", symbol: "folder")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
    }

    private func pickerLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 24)
            Text(verbatim: title)
            Spacer()
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }.frame(minHeight: 54).contentShape(Rectangle())
    }

    private func preview(_ item: PickedAttachment) -> some View {
        HStack(spacing: 12) {
            if let thumbnail = item.thumbnail {
                Image(decorative: thumbnail, scale: 1)
                    .resizable().scaledToFill().frame(width: 72, height: 72)
                    .clipShape(.rect(cornerRadius: 12))
            } else {
                Image(systemName: item.symbol).font(.title2).frame(width: 44, height: 52)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: item.value.name).lineLimit(2).truncationMode(.middle)
                Text(ByteCountFormatter.string(fromByteCount: Int64(item.value.data.count), countStyle: .file))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button {
                picked = nil
                issue = nil
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("移除附件")
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
    }

    private func load() async {
        guard let requested = selection else { return }
        issue = nil
        defer {
            if !Task.isCancelled && selection == requested {
                selection = nil
                photo = nil
            }
        }
        do {
            let item: PickedAttachment
            switch requested {
            case .file(let url):
                item = try await PickedAttachment.read(url)
            case .photo(let value):
                guard let media = try await value.loadTransferable(type: PickedAttachment.self) else {
                    throw ImportIssue.unreadable
                }
                item = media
            }
            guard !Task.isCancelled, selection == requested, !session.closed else { return }
            picked = item
        } catch {
            guard !Task.isCancelled, selection == requested, !session.closed else { return }
            issue = (error as? ImportIssue ?? .unreadable).localizedDescription
        }
    }

    private func save() {
        guard let picked, !savedOnce else { return }
        do {
            try session.save(draft, attachment: picked.value)
            savedOnce = true
            draft = ""
            saved()
            dismiss()
        } catch {
            issue = error.localizedDescription
        }
    }
}

private enum ImportIssue: LocalizedError {
    case unreadable, oversized, empty
    var errorDescription: String? {
        switch self {
        case .unreadable: "无法读取附件，请确认文件已下载并重新选择。"
        case .oversized: "文件过大，请选择更小的附件。"
        case .empty: "文件为空，请重新选择。"
        }
    }
}

/// Consume the provider's file inside its validity window. Do not request a Data
/// representation, which would materialize a whole movie before we can check its size.
private struct PickedAttachment: Transferable {
    let value: JournalImport
    let thumbnail: CGImage?

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { file in
            try await read(file.file, fromPhotos: .image)
        }
        FileRepresentation(importedContentType: .movie) { file in
            try await read(file.file, fromPhotos: .video)
        }
    }

    var symbol: String {
        switch value.kind {
        case .video: "film"
        case .audio: "waveform"
        case .file: "doc"
        case .image: "photo"
        }
    }

    static func read(_ url: URL, fromPhotos: JournalAttachment.Kind? = nil) async throws -> Self {
        guard url.isFileURL else { throw ImportIssue.unreadable }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw ImportIssue.unreadable }
        let limit = JournalImport.maxBytes
        if let size = info.fileSize, size > limit { throw ImportIssue.oversized }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while true {
            try Task.checkCancellation()
            let length = min(limit - data.count + 1, 256 * 1024)
            guard let chunk = try handle.read(upToCount: length), !chunk.isEmpty else { break }
            guard chunk.count <= limit - data.count else { throw ImportIssue.oversized }
            data.append(chunk)
        }
        guard !data.isEmpty else { throw ImportIssue.empty }

        let type = info.contentType ?? UTType(filenameExtension: url.pathExtension)
        let kind: JournalAttachment.Kind
        if let fromPhotos { kind = fromPhotos }
        else if type?.conforms(to: .image) == true { kind = .image }
        else if type?.conforms(to: .audio) == true { kind = .audio }
        else if type?.conforms(to: .movie) == true { kind = .video }
        else { kind = .file }

        var thumbnail: CGImage?
        var name = url.lastPathComponent
        if fromPhotos != nil {
            let suffix = url.pathExtension.isEmpty ? type?.preferredFilenameExtension : url.pathExtension
            name = (kind == .image ? "照片" : "视频") + (suffix.map { "." + $0 } ?? "")
        }
        if kind == .image, let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 256,
                kCGImageSourceShouldCacheImmediately: true
            ]
            thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        } else if kind == .video {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 256, height: 256)
            thumbnail = try? await generator.image(at: .zero).image
        }
        try Task.checkCancellation()
        return Self(value: JournalImport(kind: kind, name: name, data: data), thumbnail: thumbnail)
    }
}
