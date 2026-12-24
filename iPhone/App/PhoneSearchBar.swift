import SwiftUI

struct PhoneSearchBar: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    let prompt: String
    var cancel: (() -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            Button { focused.wrappedValue = true } label: {
                Image(systemName: "magnifyingglass").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("开始搜索")
            TextField("", text: $query)
                .focused(focused)
                .multilineTextAlignment(focused.wrappedValue || !query.isEmpty ? .leading : .center)
                .accessibilityLabel(prompt)
                .overlay(alignment: focused.wrappedValue ? .leading : .center) {
                    if query.isEmpty {
                        Text(prompt).foregroundStyle(.secondary)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .submitLabel(.search)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .onSubmit { focused.wrappedValue = false }
            if let cancel {
                Button(action: cancel) {
                    Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("结束搜索")
            } else if !query.isEmpty || focused.wrappedValue {
                Button { query = ""; focused.wrappedValue = false } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("清空搜索")
            } else { Color.clear.frame(width: 44, height: 44).allowsHitTesting(false) }
        }
        .font(.callout).buttonStyle(.plain)
        .modifier(EntryGlass()).padding(.horizontal, 22)
    }
}
