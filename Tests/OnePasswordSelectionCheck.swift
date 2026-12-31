import Foundation

@main enum OnePasswordSelectionCheck {
    static func main() {
        typealias Entry = OnePasswordIndex.Entry
        let account = String(repeating: "a", count: 26)
        let vault = String(repeating: "b", count: 26)
        let other = String(repeating: "c", count: 26)
        let current = OnePasswordCLI.Item(id: String(repeating: "d", count: 26), title: "Changed")
        let second = OnePasswordCLI.Item(id: String(repeating: "e", count: 26), title: "Changed")
        let gone = Entry(accountID: account, vaultID: vault, itemID: other, title: "Removed")
        let earlier = Entry(accountID: account, vaultID: vault, itemID: current.id, title: "Before")
        let elsewhere = Entry(accountID: account, vaultID: other, itemID: second.id, title: second.title)
        let another = Entry(accountID: other, vaultID: vault, itemID: second.id, title: second.title)
        var draft = OnePasswordSelection(account: account, vault: vault, items: [current, second],
                                         saved: [earlier, gone, elsewhere, another])
        precondition(draft.ids == [current.id] && draft.missing == 1)
        precondition(draft.entries.count == 1 && draft.entries[0].title == current.title)
        draft.ids = [other, second.id]
        precondition(draft.entries.map(\.itemID) == [second.id])
        let fresh = OnePasswordSelection(account: account, vault: vault, items: [current], saved: [])
        precondition(fresh.entries.isEmpty && fresh.missing == 0)
        print("PASS  1Password selection, account and vault isolation, renamed and missing logins")
    }
}
