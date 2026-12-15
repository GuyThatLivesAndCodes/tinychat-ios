import SwiftUI

struct RootView: View {
    @Environment(AppState.self) private var state
    @State private var showHistory = false
    @State private var showModels = false
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            ChatView(openModels: { showModels = true })
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { showHistory = true } label: {
                            Image(systemName: "text.bubble")
                        }
                        .accessibilityLabel("Past chats")
                    }
                    ToolbarItem(placement: .principal) {
                        EnginePill(openModels: { showModels = true }, openSettings: { showSettings = true })
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { withAnimation(.snappy) { state.newChat() } } label: {
                            Image(systemName: "square.and.pencil")
                        }
                        .accessibilityLabel("New chat")
                        .disabled(state.current == nil)
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(Theme.paper, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        }
        .sheet(isPresented: $showHistory) {
            HistoryView(openSettings: {
                showHistory = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showSettings = true }
            })
        }
        .sheet(isPresented: $showModels) { ModelLibraryView() }
        .sheet(isPresented: $showSettings) { SettingsView() }
    }
}

/// The header pill: shows which brain is answering, and lets you switch.
struct EnginePill: View {
    @Environment(AppState.self) private var state
    var openModels: () -> Void
    var openSettings: () -> Void

    var body: some View {
        Menu {
            Section("On this phone") {
                if state.models.installed.isEmpty {
                    Button("Download a model…", systemImage: "arrow.down.circle", action: openModels)
                }
                ForEach(state.models.installed) { m in
                    Button {
                        state.activeModelID = m.id
                        state.mode = .onDevice
                    } label: {
                        if state.mode == .onDevice && state.activeModelID == m.id {
                            Label(m.name, systemImage: "checkmark")
                        } else {
                            Text(m.name)
                        }
                    }
                }
            }
            Section("Online") {
                if state.remoteModels.isEmpty {
                    Button {
                        state.mode = .online
                    } label: {
                        if state.mode == .online {
                            Label("TinyChat website", systemImage: "checkmark")
                        } else {
                            Label("TinyChat website", systemImage: "globe")
                        }
                    }
                } else {
                    ForEach(state.remoteModels) { m in
                        Button {
                            state.remote.model = m.id
                            state.mode = .online
                        } label: {
                            if state.mode == .online && state.remote.model == m.id {
                                Label(m.name, systemImage: "checkmark")
                            } else {
                                Text(m.name)
                            }
                        }
                    }
                }
            }
            Divider()
            Button("Manage models", systemImage: "square.stack.3d.up", action: openModels)
            Button("Settings", systemImage: "gearshape", action: openSettings)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: state.mode.icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.ember)
                Text(state.engineLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Theme.inkSoft)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(Theme.sunk))
            .frame(maxWidth: 220)
        }
        .disabled(state.isGenerating)
        .accessibilityLabel("Model: \(state.engineLabel). Tap to switch.")
    }
}
