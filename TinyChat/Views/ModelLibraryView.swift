import SwiftUI
import UniformTypeIdentifiers

struct ModelLibraryView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss

    @State private var importing = false
    @State private var addingLink = false
    @State private var linkText = ""
    @State private var linkName = ""
    @State private var toast: String?
    @State private var confirmDelete: LocalModel?

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            List {
                Section {
                    Picker("Where TinyChat runs", selection: $state.mode) {
                        ForEach(ChatMode.allCases) { m in
                            Label(m.label, systemImage: m.icon).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                } footer: {
                    Text(state.mode == .onDevice
                         ? "Runs fully offline. Nothing you type leaves your phone."
                         : "Sends your messages to the TinyChat website. Needs internet, saves space.")
                }

                if state.mode == .onDevice {
                    onDeviceSections
                } else {
                    OnlineSettingsSection()
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.paper.ignoresSafeArea())
            .navigationTitle("Models")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
            .fileImporter(isPresented: $importing,
                          allowedContentTypes: [UTType(filenameExtension: "gguf") ?? .data, .data],
                          allowsMultipleSelection: false) { result in
                handleImport(result)
            }
            .alert("Add a model from a link", isPresented: $addingLink) {
                TextField("https://…/model.gguf", text: $linkText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("Name (optional)", text: $linkName)
                Button("Cancel", role: .cancel) {}
                Button("Add and download") { addLink() }
            } message: {
                Text("Paste a direct link to a .gguf file. Hugging Face file links work.")
            }
            .confirmationDialog("Delete this model?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                                titleVisibility: .visible, presenting: confirmDelete) { m in
                Button("Delete \(m.name)", role: .destructive) {
                    if state.activeModelID == m.id { LlamaRunner.shared.unload() }
                    state.models.delete(m)
                    if state.activeModelID == m.id { state.activeModelID = state.models.installed.first?.id }
                }
            } message: { m in
                Text("Frees \(m.sizeLabel). Your chats stay. You can download it again any time.")
            }
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(toast)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Capsule().fill(Theme.card).shadow(color: .black.opacity(0.12), radius: 10, y: 3))
                        .padding(.bottom, 20)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: toast)
        }
        .presentationDragIndicator(.visible)
        .onAppear { state.models.rescan() }
    }

    @ViewBuilder
    private var onDeviceSections: some View {
        Section("Models") {
            ForEach(state.models.models) { m in
                ModelRow(model: m, onDelete: { confirmDelete = m })
            }
        }
        Section {
            Button { importing = true } label: {
                Label("Import from Files", systemImage: "folder")
            }
            Button { linkText = ""; linkName = ""; addingLink = true } label: {
                Label("Add from a link", systemImage: "link")
            }
        } header: {
            Text("Add your own")
        } footer: {
            Text("Any TinyChat GGUF works (Parvus, Magnus, older versions). You can also drop .gguf files into Files › On My iPhone › TinyChat › Models.")
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            guard url.pathExtension.lowercased() == "gguf" else { show("That isn't a .gguf file."); return }
            do {
                let m = try state.models.importFile(at: url)
                if state.activeModel.map(state.models.isInstalled) != true { state.activeModelID = m.id }
                show("Added \(m.name)")
            } catch {
                show("Couldn't import: \(error.localizedDescription)")
            }
        case .failure(let error):
            show("Couldn't open that file: \(error.localizedDescription)")
        }
    }

    private func addLink() {
        guard let m = state.models.addLink(linkText, name: linkName) else {
            show("That link doesn't point to a .gguf file.")
            return
        }
        if !state.models.isInstalled(m) { state.models.download(m) }
        show("Downloading \(m.name)…")
    }

    private func show(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if toast == text { toast = nil }
        }
    }
}

struct ModelRow: View {
    @Environment(AppState.self) private var state
    let model: LocalModel
    var onDelete: () -> Void

    private var installed: Bool { state.models.isInstalled(model) }
    private var active: Bool { state.mode == .onDevice && state.activeModelID == model.id && installed }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(model.name).font(.headline).foregroundStyle(Theme.ink)
                        if active {
                            Text("IN USE")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Theme.moss)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Theme.moss.opacity(0.14)))
                        }
                    }
                    Text(meta).font(.caption).foregroundStyle(Theme.inkSoft)
                }
                Spacer()
                if installed && !active {
                    Button("Use") {
                        state.activeModelID = model.id
                        state.mode = .onDevice
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .disabled(state.isGenerating)
                }
            }
            Text(model.blurb)
                .font(.subheadline)
                .foregroundStyle(Theme.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            if !installed && model.downloadURL != nil {
                DownloadButton(model: model)
            }
        }
        .padding(.vertical, 6)
        .listRowBackground(Theme.card)
        .swipeActions(edge: .trailing) {
            if installed {
                Button(role: .destructive, action: onDelete) { Label("Delete", systemImage: "trash") }
            }
        }
        .contextMenu {
            if installed {
                Button("Delete from phone", systemImage: "trash", role: .destructive, action: onDelete)
            }
        }
    }

    private var meta: String {
        var parts: [String] = []
        if model.params != "?" { parts.append("\(model.params) params") }
        if model.sizeBytes > 0 { parts.append(model.sizeLabel) }
        parts.append(installed ? "On this phone" : "Not downloaded")
        return parts.joined(separator: " · ")
    }
}

struct OnlineSettingsSection: View {
    @Environment(AppState.self) private var state
    @State private var testing = false
    @State private var result: (ok: Bool, text: String)?
    @State private var serverModels: [RemoteModel] = []

    var body: some View {
        @Bindable var state = state
        Section {
            TextField("https://your-tinychat-site", text: $state.remote.baseURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            SecureField("API key (if the site needs one)", text: $state.remote.apiKey)
            if serverModels.isEmpty {
                TextField("Model id", text: $state.remote.model)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } else {
                Picker("Model", selection: $state.remote.model) {
                    ForEach(serverModels) { Text($0.name).tag($0.id) }
                }
            }
        } header: {
            Text("TinyChat website")
        } footer: {
            Text("Placeholder until the website's API is wired in. Right now this speaks the common OpenAI-style chat API.")
        }

        Section {
            Button {
                Task { await test() }
            } label: {
                HStack {
                    Label("Test connection", systemImage: "bolt.horizontal")
                    Spacer()
                    if testing { ProgressView() }
                }
            }
            .disabled(!state.remote.isConfigured || testing)

            if let result {
                Label(result.text, systemImage: result.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .font(.footnote)
                    .foregroundStyle(result.ok ? Theme.moss : Theme.warn)
            }
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        do {
            let list = try await RemoteClientFactory.make(state.remote).listModels()
            serverModels = list
            if let first = list.first, !list.contains(where: { $0.id == state.remote.model }) {
                state.remote.model = first.id
            }
            result = (true, "Connected. \(list.count) model\(list.count == 1 ? "" : "s") available.")
        } catch {
            result = (false, error.localizedDescription)
        }
    }
}
