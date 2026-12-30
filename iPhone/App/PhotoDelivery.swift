import Foundation
import SwiftUI

struct PhotoDelivery: Codable, Equatable {
    let peer: String
    let photo: JournalPhoto
    var saved = false
}

struct PhotoDeliveryButton: View {
    @Environment(PhoneSession.self) private var session
    let note: HandNote
    @State private var confirm = false
    @State private var target: UUID?
    @State private var error: String?

    var body: some View {
        if let mac = session.mac, let media = note.attachment, media.kind == .image {
            VStack(alignment: .leading, spacing: 6) {
                if let delivery = note.photoDelivery, delivery.peer == mac.journalPeer {
                    if delivery.saved {
                        Label("照片已保存到 " + mac.name, systemImage: "checkmark.circle")
                    } else {
                        Text(session.photoIssues[media.id] ?? "等待 Mac 确认保存")
                            .foregroundStyle(.secondary)
                        Button("取消发送", role: .destructive) {
                            do { try session.choosePhoto(note, device: session.device, send: false) }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                } else {
                    Button("发送这张照片到 " + mac.name + "…", systemImage: "macbook") {
                        target = session.device
                        confirm = true
                    }
                    .confirmationDialog("将原图保存到 " + mac.name + "？", isPresented: $confirm, titleVisibility: .visible) {
                        Button("发送这张照片") {
                            guard let target else { return }
                            do { try session.choosePhoto(note, device: target, send: true) }
                            catch { self.error = error.localizedDescription }
                        }
                    } message: {
                        Text("原图可能含位置等信息。两端解锁并直连时自动重试。Mac 会单独保存一份手记，取消或删除本机照片无法撤回已交给 Mac 保存的副本。")
                    }
                }
                if let error { Text(error).foregroundStyle(.secondary) }
            }
            .font(.footnote)
        }
    }
}
