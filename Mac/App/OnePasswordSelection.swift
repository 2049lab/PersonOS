import Foundation

/// A fresh vault listing is authoritative. Never transfer a selection by title,
/// across vaults, or to an item that disappeared since the previous preview.
struct OnePasswordSelection {
    let account: String
    let vault: String
    let items: [OnePasswordCLI.Item]
    let missing: Int
    var ids: Set<String>

    init(account: String, vault: String, items: [OnePasswordCLI.Item], saved: [OnePasswordIndex.Entry]) {
        self.account = account
        self.vault = vault
        self.items = items
        let prior = Set(saved.filter { $0.accountID == account && $0.vaultID == vault }.map(\.itemID))
        ids = prior.intersection(items.map(\.id))
        missing = prior.count - ids.count
    }

    var entries: [OnePasswordIndex.Entry] {
        items.filter { ids.contains($0.id) }.map {
            .init(accountID: account, vaultID: vault, itemID: $0.id, title: $0.title)
        }
    }
}
