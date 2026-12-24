import SwiftUI

/// One selector owns both the main categories and the narrower views of a thread.
struct MemoryMenu: View {
    @Binding var selection: ItemScope

    var body: some View {
        Menu {
            option(.memory, title: "全部记忆")
            Section {
                ForEach(ItemScope.memories.dropFirst()) { category in
                    option(category, title: category.name)
                }
            }
            Menu("主线分类", systemImage: "list.bullet") {
                ForEach(ItemScope.stories) { category in option(category, title: category.name) }
            }
        } label: {
            Image(systemName: selection == .memory
                  ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel("记忆类别")
        .accessibilityValue(selection == .memory ? "全部记忆" : selection.name)
    }

    private func option(_ category: ItemScope, title: String) -> some View {
        Button { selection = category } label: {
            if selection == category { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }.accessibilityIdentifier("memory.\(category.rawValue)")
    }
}
