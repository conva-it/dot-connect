import DotUI
import SwiftUI

/// Navigation only. Search stays in memory and never opens a provider session.
struct QuickJump: View {
    @EnvironmentObject private var model: Center
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool

    private func open(_ choice: JumpDestination) {
        if let item = choice.item {
            model.openAccount(item)
        } else {
            model.page = choice.page
        }
        dismiss()
    }

    var body: some View {
        let choices = JumpDestination.matches(query, accounts: model.accounts)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Paint.muted)
                TextField("Find a page or account", text: $query).textFieldStyle(.plain)
                    .font(.system(size: 16)).focused($focused).autocorrectionDisabled()
                    .onSubmit { if choices.indices.contains(index) { open(choices[index]) } }
                    .onKeyPress(.downArrow) {
                        index = min(index + 1, max(0, choices.count - 1))
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        index = max(index - 1, 0)
                        return .handled
                    }
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Close quick find")
            }.padding(18)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(choices.enumerated()), id: \.element.id) { offset, choice in
                            Button {
                                open(choice)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: choice.icon).frame(width: 22).foregroundStyle(Paint.brand)
                                    Text(choice.title).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(choice.category).font(.caption).foregroundStyle(Paint.muted)
                                    Image(systemName: "return").opacity(offset == index ? 1 : 0)
                                }.padding(.horizontal, 12).frame(height: 37)
                                    .background(
                                        Paint.brand.opacity(offset == index ? 0.1 : 0),
                                        in: RoundedRectangle(cornerRadius: 9))
                            }.buttonStyle(DotRowStyle()).id(choice.id)
                                .accessibilityAddTraits(offset == index ? .isSelected : [])
                        }
                    }.padding(8)
                }
                .overlay {
                    if choices.isEmpty {
                        ContentUnavailableView("No matches", systemImage: "magnifyingglass")
                    }
                }
                .onChange(of: choices.map(\.id)) { _, ids in
                    index = 0
                    if let first = ids.first { reader.scrollTo(first, anchor: .top) }
                }
                .onChange(of: index) { _, i in
                    if choices.indices.contains(i) { reader.scrollTo(choices[i].id) }
                }
            }
        }.frame(width: 475, height: 421).onAppear { focused = true }
    }
}
