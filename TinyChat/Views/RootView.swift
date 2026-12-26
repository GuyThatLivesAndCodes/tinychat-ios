import SwiftUI

enum AppTab: Hashable { case chat, bench, carvus, settings }

struct RootView: View {
    @Environment(AppState.self) private var state
    @State private var tab: AppTab = .chat

    var body: some View {
        TabView(selection: $tab) {
            ChatTab(openSettings: { tab = .settings })
                .tabItem { Label("Chat", systemImage: "bubble.left.and.text.bubble.right") }
                .tag(AppTab.chat)
            BenchHomeView()
                .tabItem { Label("Benchmark", systemImage: "gauge.with.dots.needle.67percent") }
                .tag(AppTab.bench)
            CarvusHomeView()
                .tabItem { Label("Carvus", systemImage: "checkerboard.rectangle") }
                .tag(AppTab.carvus)
            NavigationStack { SettingsView(embedded: true) }
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
    }
}

struct ChatTab: View {
    @Environment(AppState.self) private var state
    var openSettings: () -> Void
    @State private var showHistory = false
    @State private var showModels = false

    var body: some View {
        NavigationStack {
            ChatView(openModels: { showModels = true })
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { showHistory = true } label: {
                            Image(systemName: "clock.arrow.circlepath")
                        }
                        .accessibilityLabel("Past chats")
                    }
                    ToolbarItem(placement: .principal) {
                        EnginePill(openModels: { showModels = true })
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
        }
        .sheet(isPresented: $showHistory) {
            HistoryView(openSettings: {
                showHistory = false
                openSettings()
            })
        }
        .sheet(isPresented: $showModels) { ModelLibraryView() }
    }
}

/// The header pill: shows which brain is answering, and lets you switch.
struct EnginePill: View {
    @Environment(AppState.self) private var state
    var openModels: () -> Void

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
            .legacyPillBackground()
            .frame(maxWidth: 220)
        }
        .disabled(state.isGenerating)
        .accessibilityLabel("Model: \(state.engineLabel). Tap to switch.")
    }
}

extension View {
    /// iOS 26 draws its own glass behind toolbar items, so only older systems get a filled pill.
    @ViewBuilder
    func legacyPillBackground() -> some View {
        if #available(iOS 26.0, *) {
            self
        } else {
            self.background(Capsule().fill(Theme.sunk))
        }
    }
}
