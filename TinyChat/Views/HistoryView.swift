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
        let list = state.conversations.filter { $0.serverID == nil }.sorted { $0.updatedAt > $1.updatedAt }
        guard !q.isEmpty else { return list }
        return list.filter { c in
            c.title.lowercased().contains(q) || c.messages.contains { $0.text.lowercased().contains(q) }
        }
    }

    private var accountChats: [SiteConversation] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return state.serverChats }
        return state.serverChats.filter { ($0.title ?? "").lowercased().contains(q) || ($0.preview ?? "").lowercased().contains(q) }
    }

    @State private var renamingServer: SiteConversation?
    @State private var deletingServer: SiteConversation?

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
                if filtered.isEmpty && accountChats.isEmpty && !state.account.isSignedIn {
                    if query.isEmpty {
                        ContentUnavailableView {
                            Label("No chats yet", systemImage: "bubble.left.and.bubble.right")
                        } description: {
                            Text("Your conversations will show up here. Sign in under Settings to keep online chats on your account too.")
                        }
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                } else {
                    List {
                        if state.account.isSignedIn {
                            Section {
                                if accountChats.isEmpty {
                                    Text(state.serverChatsStatus == .loading ? "Loading your chats…" : "No chats on your account yet. Online chats you start now are saved there.")
                                        .font(.footnote).foregroundStyle(Theme.inkSoft)
                                        .listRowBackground(Theme.card)
                                }
                                ForEach(accountChats, id: \.id) { sc in serverRow(sc) }
                            } header: {
                                HStack {
                                    Text("Your account")
                                    Spacer()
                                    if case .failed = state.serverChatsStatus {
                                        Text("Offline").foregroundStyle(Theme.warn)
                                    }
                                }
                            } footer: {
                                Text("Synced with guythatlives.net.")
                            }
                        }
                        ForEach(groups) { group in
                            Section(state.account.isSignedIn ? "On this phone · \(group.id)" : group.id) {
                                ForEach(group.items) { convo in
                                    row(convo)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .refreshable { await state.refreshServerChats() }
                }
            }
            .background(Backdrop(intensity: 0.5))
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
            .task { await state.refreshServerChats() }
            .alert("Rename chat", isPresented: Binding(get: { renamingServer != nil }, set: { if !$0 { renamingServer = nil } })) {
                TextField("Title", text: $newTitle)
                Button("Cancel", role: .cancel) { renamingServer = nil }
                Button("Save") {
                    if let r = renamingServer { state.renameServer(r.id, to: newTitle) }
                    renamingServer = nil
                }
            }
            .confirmationDialog("Delete this chat?", isPresented: Binding(get: { deletingServer != nil }, set: { if !$0 { deletingServer = nil } }), titleVisibility: .visible) {
                Button("Delete chat", role: .destructive) {
                    if let d = deletingServer { withAnimation { state.deleteServer(d.id) } }
                    deletingServer = nil
                }
            } message: { Text("It's removed from your account and the website too. This can't be undone.") }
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

    private func serverRow(_ sc: SiteConversation) -> some View {
        let isOpen = state.current?.serverID == sc.id
        return Button {
            Task { await state.openServerChat(sc.id) }
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(sc.title ?? "Chat")
                            .font(.body.weight(.medium))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                        if (sc.kind ?? "chat") != "chat" {
                            Text("Custom").font(.caption2.weight(.semibold)).foregroundStyle(Theme.inkSoft)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Theme.sunk, in: Capsule())
                        }
                    }
                    Text((sc.preview ?? "").replacingOccurrences(of: "\n", with: " "))
                        .font(.subheadline)
                        .foregroundStyle(Theme.inkSoft)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if isOpen {
                    Circle().fill(Theme.ember).frame(width: 8, height: 8).accessibilityLabel("Open now")
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Theme.card)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { deletingServer = sc } label: { Label("Delete", systemImage: "trash") }
        }
        .contextMenu {
            Button("Rename", systemImage: "pencil") { newTitle = sc.title ?? ""; renamingServer = sc }
            Button("Delete", systemImage: "trash", role: .destructive) { deletingServer = sc }
        }
    }

    private func transcript(_ c: Conversation) -> String {
        c.messages.map { ($0.role == .user ? "You: " : "TinyChat: ") + $0.text }.joined(separator: "\n\n")
    }
}
