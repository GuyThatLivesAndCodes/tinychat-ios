import Foundation
import Observation
import UIKit

enum ChatMode: String, Codable, CaseIterable, Identifiable {
    case onDevice, online
    var id: String { rawValue }
    var label: String { self == .onDevice ? "On this phone" : "Online" }
    var icon: String { self == .onDevice ? "iphone" : "globe" }
}

/// Everything the UI needs: chats, settings, and the current reply being written.
@MainActor
@Observable
final class AppState {
    // Persisted
    var conversations: [Conversation] = [] { didSet { scheduleSave() } }
    var currentID: UUID?
    var mode: ChatMode = .onDevice {
        didSet {
            saveSettings()
            if mode == .online, oldValue != .online { Task { await refreshRemoteModels() } }
        }
    }
    var activeModelID: String? { didSet { saveSettings() } }
    var generation = GenerationSettings() { didSet { saveSettings() } }
    var remote = RemoteConfig() { didSet { saveSettings() } }
    var hapticsOn = true { didSet { saveSettings() } }

    // Live
    let models = ModelStore()
    let bench: BenchStore
    let carvus: CarvusStore
    /// Navigation inside the Carvus tab (game ids).
    var carvusPath: [UUID] = []
    private(set) var isGenerating = false
    private(set) var isLoadingModel = false
    /// True between "send" and the first word arriving (drives the typing dots).
    private(set) var isWaitingForFirstToken = false
    var errorBanner: String?
    /// Models the website offers (filled from GET /v1/models).
    private(set) var remoteModels: [RemoteModel] = []
    private(set) var remoteStatus: RemoteStatus = .unknown

    enum RemoteStatus: Equatable { case unknown, checking, ok, failed(String) }

    @ObservationIgnored private var genTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init() {
        bench = BenchStore()
        carvus = CarvusStore()
        loadSettings()
        loadConversations()
        if activeModelID == nil || models.model(id: activeModelID).map(models.isInstalled) != true {
            activeModelID = models.installed.first?.id
        }
        if mode == .online { Task { await refreshRemoteModels() } }
    }

    /// Asks the website which models it has, and picks the newest TinyChat if none is chosen.
    @discardableResult
    func refreshRemoteModels() async -> Bool {
        guard remote.isConfigured else { remoteStatus = .failed(RemoteError.notConfigured.localizedDescription); return false }
        remoteStatus = .checking
        do {
            let list = try await RemoteClientFactory.make(remote).listModels()
            remoteModels = list
            if list.isEmpty { throw RemoteError.noModels }
            if !list.contains(where: { $0.id == remote.model }), let pick = RemoteModel.preferred(list) {
                remote.model = pick.id
            }
            remoteStatus = .ok
            return true
        } catch {
            remoteStatus = .failed(error.localizedDescription)
            return false
        }
    }

    var remoteModelName: String {
        remoteModels.first { $0.id == remote.model }?.name
            ?? (remote.model.isEmpty ? "TinyChat online" : ModelStore.prettyName(remote.model))
    }

    // MARK: Current chat

    var current: Conversation? {
        guard let id = currentID else { return nil }
        return conversations.first { $0.id == id }
    }

    var activeModel: LocalModel? { models.model(id: activeModelID) }

    /// Short label for the header pill.
    var engineLabel: String {
        switch mode {
        case .onDevice: return activeModel?.name.replacingOccurrences(of: "TinyChat ", with: "") ?? "No model"
        case .online: return remoteModelName.replacingOccurrences(of: "TinyChat ", with: "")
        }
    }

    var canChat: Bool {
        switch mode {
        case .onDevice: return activeModel.map(models.isInstalled) == true
        case .online: return remote.isConfigured
        }
    }

    func newChat() {
        stop()
        if let cur = current, cur.messages.isEmpty { return } // already on a blank chat
        currentID = nil
    }

    func open(_ convo: Conversation) {
        stop()
        currentID = convo.id
    }

    func delete(_ convo: Conversation) {
        if convo.id == currentID { stop(); currentID = nil }
        conversations.removeAll { $0.id == convo.id }
    }

    func rename(_ convo: Conversation, to title: String) {
        guard let i = conversations.firstIndex(where: { $0.id == convo.id }) else { return }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        conversations[i].title = t.isEmpty ? "Untitled" : t
    }

    func deleteAllChats() {
        stop()
        conversations.removeAll()
        currentID = nil
    }

    // MARK: Sending

    func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isGenerating else { return }
        guard !bench.isRunning else {
            errorBanner = "A benchmark is running. Chat again once it's done (or stop it in the Benchmark tab)."
            return
        }
        guard canChat else {
            errorBanner = mode == .onDevice
                ? "Download a model first, then we can talk."
                : RemoteError.notConfigured.errorDescription
            return
        }
        if currentID == nil || current == nil {
            let convo = Conversation()
            conversations.insert(convo, at: 0)
            currentID = convo.id
        }
        mutateCurrent { c in
            c.messages.append(ChatMessage(role: .user, text: text))
            c.autoTitle()
        }
        if hapticsOn { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
        startReply()
    }

    /// Throws away the last reply and writes a new one.
    func regenerate() {
        guard !isGenerating, let c = current, let last = c.messages.last else { return }
        if last.role == .assistant { mutateCurrent { $0.messages.removeLast() } }
        guard current?.messages.last?.role == .user else { return }
        startReply()
    }

    /// Lets you fix your last message and resend it.
    func editLastUserMessage() -> String? {
        guard !isGenerating, let c = current, let idx = c.messages.lastIndex(where: { $0.role == .user }) else { return nil }
        let text = c.messages[idx].text
        mutateCurrent { $0.messages.removeSubrange(idx...) }
        return text
    }

    func deleteMessage(_ msg: ChatMessage) {
        guard !isGenerating else { return }
        mutateCurrent { $0.messages.removeAll { $0.id == msg.id } }
    }

    func stop() {
        guard genTask != nil else { return }
        genTask?.cancel()
        genTask = nil
        // Only stop the model if a chat reply is what's running (never cut off a benchmark case).
        if mode == .onDevice, isGenerating, !bench.isRunning { LlamaRunner.shared.cancel() }
    }

    private func startReply() {
        guard let convo = current else { return }
        var turns: [ChatTurn] = []
        let sys = generation.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sys.isEmpty { turns.append(ChatTurn(role: .system, text: sys)) }
        turns += convo.messages.filter { !$0.text.isEmpty }.map { ChatTurn(role: $0.role, text: $0.text) }

        let label: String
        switch mode {
        case .onDevice: label = (activeModel?.name ?? "TinyChat") + " · on this phone"
        case .online: label = remoteModelName + " · online"
        }
        let replyID = UUID()
        mutateCurrent { $0.messages.append(ChatMessage(id: replyID, role: .assistant, text: "", modelLabel: label)) }

        isGenerating = true
        isWaitingForFirstToken = true
        let settings = generation
        let mode = self.mode
        let remoteCfg = remote
        let modelPath = activeModel.map { models.fileURL(for: $0).path }

        genTask = Task { [weak self] in
            guard let self else { return }
            var got = ""
            do {
                let stream: AsyncThrowingStream<String, Error>
                switch mode {
                case .onDevice:
                    guard let path = modelPath else { throw LlamaError.notLoaded }
                    if LlamaRunner.shared.loadedPath != path {
                        self.isLoadingModel = true
                        defer { self.isLoadingModel = false }
                        try await LlamaRunner.shared.load(path: path)
                    }
                    stream = LlamaRunner.shared.generate(turns: turns, settings: settings)
                case .online:
                    var cfg = remoteCfg
                    if cfg.model.isEmpty {
                        // First message online: find out what the website has.
                        _ = await self.refreshRemoteModels()
                        cfg = self.remote
                        if cfg.model.isEmpty { throw RemoteError.noModels }
                    }
                    stream = RemoteClientFactory.make(cfg)
                        .streamReply(model: cfg.model, turns: turns, settings: settings)
                }
                var lastFlush = Date.distantPast
                for try await piece in stream {
                    if Task.isCancelled { break }
                    got += piece
                    // Light throttling keeps scrolling smooth on long replies.
                    if Date().timeIntervalSince(lastFlush) > 0.04 {
                        lastFlush = Date()
                        self.setReply(replyID, text: got)
                    }
                }
                self.setReply(replyID, text: got)
                if got.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !Task.isCancelled {
                    self.setReply(replyID, text: "", note: "No reply came back. Try again?")
                }
            } catch is CancellationError {
                self.setReply(replyID, text: got)
            } catch {
                self.setReply(replyID, text: got, note: error.localizedDescription)
            }
            if Task.isCancelled, got.isEmpty { self.removeMessage(replyID) }
            self.isGenerating = false
            self.isWaitingForFirstToken = false
            self.genTask = nil
            self.scheduleSave()
        }
    }

    private func setReply(_ id: UUID, text: String, note: String? = nil) {
        if !text.isEmpty { isWaitingForFirstToken = false }
        mutateConversation(containing: id) { c in
            guard let i = c.messages.firstIndex(where: { $0.id == id }) else { return }
            c.messages[i].text = text.trimmingLeadingWhitespace()
            if let note { c.messages[i].note = note }
        }
    }

    private func removeMessage(_ id: UUID) {
        mutateConversation(containing: id) { $0.messages.removeAll { $0.id == id } }
    }

    private func mutateCurrent(_ body: (inout Conversation) -> Void) {
        guard let i = conversations.firstIndex(where: { $0.id == currentID }) else { return }
        body(&conversations[i])
        conversations[i].updatedAt = Date()
    }

    private func mutateConversation(containing msgID: UUID, _ body: (inout Conversation) -> Void) {
        guard let i = conversations.firstIndex(where: { $0.messages.contains { $0.id == msgID } }) else { return }
        body(&conversations[i])
    }

    // MARK: Persistence

    nonisolated private static let chatsURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("conversations.json")
    }()

    private func loadConversations() {
        guard let data = try? Data(contentsOf: Self.chatsURL),
              let list = try? JSONDecoder().decode([Conversation].self, from: data) else { return }
        conversations = list.filter { !$0.messages.isEmpty }.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = conversations
        let url = Self.chatsURL
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 600_000_000)
            if Task.isCancelled { return }
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: [.atomic, .completeFileProtection])
            }
        }
    }

    private struct SavedSettings: Codable {
        var mode: ChatMode
        var activeModelID: String?
        var generation: GenerationSettings
        var remote: RemoteConfig
        var hapticsOn: Bool?
    }

    @ObservationIgnored private var loadingSettings = false

    private func loadSettings() {
        loadingSettings = true
        defer { loadingSettings = false }
        guard let data = UserDefaults.standard.data(forKey: "settings.v1"),
              let s = try? JSONDecoder().decode(SavedSettings.self, from: data) else { return }
        mode = s.mode
        activeModelID = s.activeModelID
        generation = s.generation
        remote = s.remote
        hapticsOn = s.hapticsOn ?? true
    }

    private func saveSettings() {
        guard !loadingSettings else { return }
        let s = SavedSettings(mode: mode, activeModelID: activeModelID, generation: generation, remote: remote, hapticsOn: hapticsOn)
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: "settings.v1") }
    }
}

// MARK: - Benchmark targets

struct TargetOption: Identifiable, Hashable {
    let target: ModelTarget
    let name: String
    var id: ModelTarget { target }
    var icon: String { target.isOnline ? "globe" : "iphone" }
    var detail: String { target.isOnline ? "Online" : "On this phone" }
}

extension AppState {
    /// Everything a benchmark can run on right now.
    var benchTargets: [TargetOption] {
        models.installed.map { TargetOption(target: .local($0.id), name: $0.name) }
            + remoteModels.map { TargetOption(target: .online($0.id), name: $0.name) }
    }

    func name(for target: ModelTarget) -> String {
        switch target {
        case .local(let id): return models.model(id: id)?.name ?? ModelStore.prettyName(id)
        case .online(let id): return remoteModels.first { $0.id == id }?.name ?? ModelStore.prettyName(id)
        }
    }

    /// The bench target if it's still usable, else a sensible default.
    var resolvedBenchTarget: ModelTarget? {
        let options = benchTargets.map(\.target)
        if let t = bench.target, options.contains(t) { return t }
        if mode == .onDevice, let id = activeModelID, options.contains(.local(id)) { return .local(id) }
        if mode == .online, !remote.model.isEmpty, options.contains(.online(remote.model)) { return .online(remote.model) }
        return options.first
    }
}

extension String {
    func trimmingLeadingWhitespace() -> String {
        String(drop(while: { $0 == " " || $0 == "\n" }))
    }
}
