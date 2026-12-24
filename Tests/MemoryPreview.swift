import SwiftUI

/// Standalone review reader. Compile with Mac/Insights/MemorySnapshot.swift.
/// Opens a sibling snapshot independently of the installed app or its data stores.
@main struct MemoryPreview: App {
    private let snapshot: MemorySnapshot?
    init() {
        let url = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("snapshot.json")
        snapshot = try? MemorySnapshot.read(url)
        if CommandLine.arguments.contains("--check") {
            guard let snapshot else { exit(1) }
            let all = snapshot.visible(excluding: "", through: "")
            let outline = snapshot.outline(all)
            guard all.count == snapshot.claims.count,
                  Set(outline.map(\.item.id)) == Set(snapshot.entities.filter { $0.kind == .goal }.map(\.id)) else { exit(2) }
            for channel in Set(snapshot.evidence.map(\.channel)) {
                let ids = Set(snapshot.evidence.filter { $0.channel == channel }.map(\.id))
                guard snapshot.visible(excluding: channel, through: "").allSatisfy({ ids.isDisjoint(with: $0.refs) }) else { exit(3) }
            }
            print("PASS preview", snapshot.entities.count, all.count, snapshot.evidence.count, outline.count)
            exit(0)
        }
    }

    var body: some Scene {
        Window("PersonOS · 离线核对", id: "review") {
            if let snapshot {
                MemorySnapshotView(snapshot: snapshot, close: { NSApplication.shared.terminate(nil) })
                    .frame(minWidth: 850, minHeight: 570)
            } else {
                ContentUnavailableView("无法读取同目录下的 snapshot.json", systemImage: "doc")
            }
        }.defaultSize(width: 1080, height: 770)
    }
}
