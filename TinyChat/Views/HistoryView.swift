import SwiftUI

struct HistoryView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    var openSettings: () -> Void

    @State private var query = ""
    @State private var renaming: Conversation?
    @State private var newTitle = ""

    private var filtered: [Conversation] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = state.conversations.sorted { $0.updatedAt > $1.updatedAt }
        guard !q.isEmpty else { return list }
        return list.filter { c in
            c.title.lowercased().contains(q) || c.messages.contains { $0.text.lowercased().contains(q) }
        }
    }

    struct ChatGroup: Identifiable { let id: String; let items: [Conversation] }

    private var groups: [ChatGroup] {
        let cal = Calendar.current
        var today: [Conversation] = [], yesterday: [Conversation] = [], week: [Conversation] = [], older: [Conversation] = []
        for c in filtered {
            if cal.isDateInToday(c.updatedAt) { today.append(c) }
            else if cal.isDateInYesterday(c.updatedAt) { yesterday.append(c) }
            else if c.updatedAt > Date().addingTimeInterval(-7 * 86400) { week.append(c) }
            else { older.append(c) }
        }
        return [ChatGroup(id: "Today", items: today), ChatGroup(id: "Yesterday", items: yesterday),
                ChatGroup(id: "This week", items: week), ChatGroup(id: "Earlier", items: older)].filter { !$0.items.isEmpty }
    }

    var body: some View {
        NavigationStack {
            Group {
                if state.conversations.isEmpty {
                    ContentUnavailableView {
                        Label("No chats yet", systemImage: "bubble.left.and.bubble.right")
                    } description: {
                        Text("Your conversations will show up here. They stay on this phone.")
                    }
                } else if filtered.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    List {
                        ForEach(groups) { group in
                            Section(group.id) {
                                ForEach(group.items) { convo in
                                    row(convo)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Theme.paper.ignoresSafeArea())
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search chats")
            .navigationTitle("Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { openSettings() } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        state.newChat()
                        dismiss()
                    } label: {
                        Label("New chat", systemImage: "square.and.pencil")
                            .labelStyle(.titleAndIcon)
                    }
                }
            }
            .alert("Rename chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Title", text: $newTitle)
                Button("Cancel", role: .cancel) { renaming = nil }
                Button("Save") {
                    if let r = renaming { state.rename(r, to: newTitle) }
                    renaming = nil
                }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private func row(_ convo: Conversation) -> some View {
        Button {
            state.open(convo)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(convo.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Text(convo.preview)
                        .font(.subheadline)
                        .foregroundStyle(Theme.inkSoft)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if convo.id == state.currentID {
                    Circle().fill(Theme.ember).frame(width: 8, height: 8)
                        .accessibilityLabel("Open now")
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Theme.card)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { withAnimation { state.delete(convo) } } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .contextMenu {
            Button("Rename", systemImage: "pencil") {
                newTitle = convo.title
                renaming = convo
            }
            ShareLink(item: transcript(convo)) { Label("Share", systemImage: "square.and.arrow.up") }
            Button("Delete", systemImage: "trash", role: .destructive) { state.delete(convo) }
        }
    }

    private func transcript(_ c: Conversation) -> String {
        c.messages.map { ($0.role == .user ? "You: " : "TinyChat: ") + $0.text }.joined(separator: "\n\n")
    }
}
