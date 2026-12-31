import SwiftUI

extension ImportCheck {
    // Lay out the production sheets offline. Never open a panel or drive the user's app.
    private func render(_ content: some View, _ name: String) throws {
        let renderer = ImageRenderer(content: content.background(Color.white).environment(\.colorScheme, .light))
        guard let image = renderer.cgImage, image.width > 1, image.height > 1,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw LocalFailure("Could not render \(name)") }
        try png.write(to: stage.appendingPathComponent(name + ".png"))
    }

    func installDirectory() async throws -> HubEntry {
        await hub.addSource(plan.source)
        guard hub.issue.isEmpty, let item = hub.entries.first(where: { $0.package.id == plan.slug && !$0.source.isDefault }),
              item.canInstall, !item.installed, item.snapshotUsesFile, item.digest == plan.digest,
              item.disclosure == plan.disclosure, item.checkInterval == 60,
              Set(item.package.permissions) == ["local-client", "selected-files"] else {
            throw LocalFailure("Market preview mismatch · \(hub.issue)")
        }
        let listing = HubBrowser(category: .imports, sourceID: item.source.id).listing(hub.entries, query: plan.slug)
        guard listing.groups[.imports]?.contains(item) == true else { throw LocalFailure("Collector hidden in market") }
        let review = HubReview.install(item)
        try render(HubReviewView(change: review, confirm: {}), "directory")
        try render(HubCollectionPreview(item: item).frame(width: 440), "preview")
        gallery.apply(review)
        try await wait("directory install") { installed != nil && !hub.busy }
        guard let live = installed, !live.active, HubSnapshot.grant(live) == nil,
              live.installedDisclosure == plan.disclosure else { throw LocalFailure("Install granted access") }
        print("PASS  Local directory → file imports → review and preview → inactive install")
        return live
    }

    func connect(_ item: HubEntry, checked: Int, writes: Int) async throws -> HubSnapshot {
        let options = ["input": input.path, "account": Library.hash("default")]
        await hub.connectSnapshot(item, options: options, credentials: [:])
        let report = HubSnapshot.Report(checked: checked, writes: writes)
        try await wait("connect") { installed?.status.hasSuffix(report.summary) == true }
        guard let live = installed, live.active, let job = HubSnapshot.grant(live),
              job.grantID != nil, !job.secret else { throw LocalFailure("Missing selected-file grant") }
        try render(gallery.actions(live).frame(width: 450), "connected")
        return job
    }

    private func revoked(_ item: HubEntry, _ job: HubSnapshot) async throws {
        do {
            _ = try await job.scan(item)
            throw LocalFailure("A stale grant could scan")
        } catch is CancellationError {}
    }

    private func installZip(_ filename: String, digest: String, updating: Bool) async throws -> HubEntry {
        gallery.market.review = nil
        gallery.inspect(stage.appendingPathComponent(filename))
        try await wait("ZIP review") { gallery.market.review != nil }
        guard let review = gallery.market.review, review.localURL != nil, review.item.isLocal,
              review.item.canInstall, review.item.digest == digest,
              review.item.isUpdate == updating, review.item.disclosure == nil else {
            throw LocalFailure("Unexpected local archive preview")
        }
        try render(HubReviewView(change: review, confirm: {}), updating ? "update" : "zip")
        gallery.apply(review)
        try await wait("ZIP install") { installed?.installedDigest == digest && !hub.busy }
        guard let item = installed, gallery.market.installedOnly, !item.active, HubSnapshot.grant(item) == nil,
              HubBrowser(installedOnly: true).listing(hub.entries, query: plan.slug).groups[.imports]?.contains(item) == true
        else { throw LocalFailure("ZIP did not land in Installed without a grant") }
        return item
    }

    func exerciseManagement(_ item: HubEntry, job: HubSnapshot, count: Int) async throws {
        await hub.removeSource(item.source)
        guard installed?.active == true, HubSnapshot.grant(item)?.grantID == job.grantID else {
            throw LocalFailure("Removing a market unexpectedly disconnected the package")
        }
        await hub.disconnect(item)
        guard !hub.busy, installed?.active == false, HubSnapshot.grant(item) == nil else {
            throw LocalFailure("Disconnect did not revoke access")
        }
        try FileManager.default.removeItem(at: input)
        try await revoked(item, job) // Must stop before even checking input availability.
        try replaceInput("updated")
        let reconnect = try await connect(item, checked: count, writes: 0)
        try await revoked(item, job)
        await hub.remove(item)
        try await revoked(item, reconnect)
        guard installed == nil else { throw LocalFailure("Uninstall left a copy behind") }
        print("PASS  Market removal kept consent, disconnect and reconnect blocked the obsolete grant")

        let zip = try await installZip("current.zip", digest: plan.digest, updating: false)
        let grant = try await connect(zip, checked: count, writes: 0)
        let next = try await installZip("upgrade.zip", digest: plan.upgradeDigest, updating: true)
        try await revoked(zip, grant)
        guard !FileManager.default.fileExists(atPath: HubStore.root
            .appendingPathComponent("packages/\(plan.slug)/\(plan.digest)").path) else {
            throw LocalFailure("Old worker survived the upgrade")
        }
        guard next.snapshotUsesFile else { throw LocalFailure("Upgrade needs a new connection type") }
        let renewed = try await connect(next, checked: count, writes: 0)
        try await revoked(zip, grant)
        await hub.remove(next)
        try await revoked(next, renewed)
        guard hub.issue.isEmpty, installed == nil, HubSnapshot.grant(next) == nil,
              !FileManager.default.fileExists(atPath: HubStore.root.appendingPathComponent("packages/\(plan.slug)").path)
        else { throw LocalFailure("Package removal failed") }
        print("PASS  ZIP reinstall and fresh grant after upgrade wrote zero, uninstall revoked access")
    }
}
