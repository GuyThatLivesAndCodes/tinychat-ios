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
    let account = AccountStore()
    /// Your chats on the website (summaries), newest first.
    private(set) var serverChats: [SiteConversation] = []
    private(set) var serverChatsStatus: AccountStore.Status = .unknown
    /// Optional per-chat options for website models that support them.
    var searchOn = false
    var effort: String?
    /// The website is still finishing a reply after the connection dropped.
    private(set) var reconnecting = false
    @ObservationIgnored private var pendingEditID: String?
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
        carvus.account = account
        loadSettings()
        loadConversations()
        if activeModelID == nil || models.model(id: activeModelID).map(models.isInstalled) != true {
            activeModelID = models.installed.first?.id
        }
        account.onChange = { [weak self] in self?.accountChanged() }
        Task {
            await account.start()
            if mode == .online { await refreshRemoteModels() }
            if account.isSignedIn { await refreshServerChats(); carvus.syncNow() }
        }
    }

    /// Asks the website which models it has, and picks the newest TinyChat if none is chosen.
    @discardableResult
    func refreshRemoteModels() async -> Bool {
        guard remote.isConfigured else { remoteStatus = .failed(RemoteError.notConfigured.localizedDescription); return false }
        remoteStatus = .checking
        do {
            if account.config == nil { await account.loadConfig() }
            var list: [RemoteModel]
            if let c = account.config, remote.baseURL == RemoteConfig.defaultBaseURL {
                // The website's own list: featured first, "more" next, legacy last.
                let ms = c.chat.models
                list = (ms.filter { $0.featured == true && $0.legacy != true }
                        + ms.filter { $0.featured != true && $0.legacy != true }
                        + ms.filter { $0.legacy == true }).map(RemoteModel.init(site:))
                if !list.contains(where: { $0.id == remote.model }),
                   let d = c.chat.defaultModel, let m = list.first(where: { $0.file == d }) {
                    remote.model = m.id
                }
            } else {
                list = try await RemoteClientFactory.make(remote).listModels()
            }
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

    /// Online chats go through your account (saved on the website) when you're signed in.
    var synced: Bool { mode == .online && account.isSignedIn && account.configStatus != .notLive && remote.baseURL == RemoteConfig.defaultBaseURL }

    var remoteModel: RemoteModel? { remoteModels.first { $0.id == remote.model } }

    func newChat() {
        detachSynced()
        stop()
        if let cur = current, cur.messages.isEmpty { return } // already on a blank chat
        currentID = nil
    }

    func open(_ convo: Conversation) {
        detachSynced()
        stop()
        currentID = convo.id
    }

    func delete(_ convo: Conversation) {
        if convo.id == currentID { stop(); currentID = nil }
        conversations.removeAll { $0.id == convo.id }
        if let sid = convo.serverID { deleteServerChat(sid) }
    }

    func rename(_ convo: Conversation, to title: String) {
        guard let i = conversations.firstIndex(where: { $0.id == convo.id }) else { return }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        conversations[i].title = t.isEmpty ? "Untitled" : t
        if let sid = convo.serverID { renameServerChat(sid, to: conversations[i].title) }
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
        if current?.readOnly == true {
            errorBanner = "This chat was made in the website's Custom mode. Open it there to carry on."
            return
        }
        // A chat kept on this phone stays local; new chats go to your account when you're signed in.
        let useServer = synced && (current == nil || current?.serverID != nil)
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
        if useServer {
            var body: [String: Any] = ["message": text]
            if let sid = current?.serverID {
                body["conversation"] = sid
                if let edit = pendingEditID { body["edit"] = edit }
            }
            pendingEditID = nil
            startSyncedReply(body)
        } else {
            pendingEditID = nil
            startReply()
        }
    }

    /// Throws away the last reply and writes a new one.
    func regenerate() {
        guard !isGenerating, let c = current, let last = c.messages.last else { return }
        if let sid = c.serverID, synced {
            guard last.role == .assistant, let rid = last.serverID else { return }
            mutateCurrent { $0.messages.removeLast() }
            startSyncedReply(["conversation": sid, "retry": rid])
            return
        }
        if last.role == .assistant { mutateCurrent { $0.messages.removeLast() } }
        guard current?.messages.last?.role == .user else { return }
        startReply()
    }

    /// Lets you fix your last message and resend it.
    func editLastUserMessage() -> String? {
        guard !isGenerating, let c = current, let idx = c.messages.lastIndex(where: { $0.role == .user }) else { return nil }
        let text = c.messages[idx].text
        pendingEditID = c.serverID != nil ? c.messages[idx].serverID : nil
        mutateCurrent { $0.messages.removeSubrange(idx...) }
        return text
    }

    func deleteMessage(_ msg: ChatMessage) {
        guard !isGenerating else { return }
        mutateCurrent { $0.messages.removeAll { $0.id == msg.id } }
    }

    func stop() {
        guard genTask != nil else { return }
        if syncingConversation == "pending" { return }
        if let sid = syncingConversation, sid != "pending" {
            // Closing the connection isn't enough on the website; it keeps what was written so far.
            let client = account.client
            Task { _ = try? await client.json("/api/app/chat/stop", method: "POST", body: ["conversation": sid], retry: false) }
            return
        }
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

    // MARK: Synced chats (the website's app API)

    @ObservationIgnored private var syncingConversation: String?
    @ObservationIgnored private var syncToken = 0

    /// Leaving a chat while the website replies: stop listening here. The website still finishes and saves it.
    private func detachSynced() {
        guard syncingConversation != nil else { return }
        syncToken += 1
        let t = genTask
        genTask = nil
        isGenerating = false
        isWaitingForFirstToken = false
        syncingConversation = nil
        t?.cancel()
    }

    private func accountChanged() {
        if !account.isSignedIn {
            serverChats = []
            serverChatsStatus = .unknown
            // Website chats leave the phone with the account; local ones stay.
            conversations.removeAll { $0.serverID != nil }
            if current == nil { currentID = nil }
        } else {
            Task { await refreshServerChats(); await refreshRemoteModels() }
        }
        carvus.syncNow()
    }

    func refreshServerChats() async {
        guard account.isSignedIn else { return }
        serverChatsStatus = .loading
        do {
            let list = try await account.client.decode([SiteConversation].self, "/api/app/conversations", key: "conversations")
            serverChats = list
            serverChatsStatus = .ok
            // Drop cached copies of chats deleted on the website.
            let ids = Set(list.map(\.id))
            conversations.removeAll { $0.serverID.map { !ids.contains($0) } ?? false && $0.id != currentID }
        } catch {
            account.handle(error)
            serverChatsStatus = (error as? SiteError)?.status == 404 ? .notLive : .failed(error.localizedDescription)
        }
    }

    /// Opens a chat from your account (loads it fresh from the website).
    func openServerChat(_ id: String) async {
        detachSynced()
        stop()
        if let local = conversations.first(where: { $0.serverID == id }) { currentID = local.id }
        do {
            let sc = try await account.client.decode(SiteConversation.self, "/api/app/conversation?id=\(id)", key: "conversation")
            let localID = upsert(sc)
            currentID = localID
            if sc.replying == true { followReply(sid: id) }
        } catch {
            account.handle(error)
            errorBanner = error.localizedDescription
        }
    }

    /// Shows another version of a message ("1 / 2" arrows).
    func selectVersion(of msg: ChatMessage, to versionID: String) {
        guard let sid = current?.serverID, !isGenerating else { return }
        Task {
            do {
                let obj = try await account.client.json("/api/app/conversation/select", method: "POST", body: ["id": sid, "message": versionID])
                if let sc = Self.decodeConversation(obj["conversation"]) { _ = upsert(sc) }
            } catch { account.handle(error); errorBanner = error.localizedDescription }
        }
    }

    func sendFeedback(_ msg: ChatMessage, up: Bool) {
        guard let c = current, let i = c.messages.firstIndex(where: { $0.id == msg.id }) else { return }
        let prompt = c.messages[..<i].last(where: { $0.role == .user })?.text ?? ""
        let verdict = up ? "up" : "down"
        mutateCurrent { c in if let k = c.messages.firstIndex(where: { $0.id == msg.id }) { c.messages[k].feedback = verdict } }
        let body: [String: Any] = ["verdict": verdict, "prompt": prompt, "response": msg.text,
                                   "model": remoteModel?.file ?? remote.model]
        let client = account.client
        Task { _ = try? await client.json("/api/feedback", method: "POST", body: body, retry: false) }
    }

    /// Deletes a chat from your account (and its copy here).
    func deleteServer(_ sid: String) {
        if let local = conversations.first(where: { $0.serverID == sid }) {
            if local.id == currentID { detachSynced(); currentID = nil }
            conversations.removeAll { $0.id == local.id }
        }
        deleteServerChat(sid)
    }

    func renameServer(_ sid: String, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if let i = conversations.firstIndex(where: { $0.serverID == sid }) { conversations[i].title = t }
        renameServerChat(sid, to: t)
    }

    private func deleteServerChat(_ sid: String) {
        serverChats.removeAll { $0.id == sid }
        let client = account.client
        Task { do { _ = try await client.json("/api/app/conversation/delete", method: "POST", body: ["id": sid]) } catch { account.handle(error) } }
    }

    private func renameServerChat(_ sid: String, to title: String) {
        if let i = serverChats.firstIndex(where: { $0.id == sid }) { serverChats[i].title = title }
        let client = account.client
        Task { do { _ = try await client.json("/api/app/conversation/rename", method: "POST", body: ["id": sid, "title": title]) } catch { account.handle(error) } }
    }

    private func startSyncedReply(_ body: [String: Any]) {
        guard let localID = currentID else { return }
        var body = body
        if let file = remoteModel?.file { body["model"] = file }
        if remoteModel?.search == true { body["search"] = searchOn ? "on" : "off" }
        if remoteModel?.effort == true, let effort { body["effort"] = effort }
        body["temperature"] = generation.temperature
        body["maxTokens"] = generation.maxReplyTokens

        let label = remoteModelName + " · your account"
        let replyID = UUID()
        mutateCurrent { $0.messages.append(ChatMessage(id: replyID, role: .assistant, text: "", modelLabel: label)) }
        isGenerating = true
        isWaitingForFirstToken = true
        syncingConversation = current?.serverID ?? "pending"
        syncToken += 1
        let token = syncToken
        let client = account.client

        genTask = Task { [weak self] in
            guard let self else { return }
            var got = ""
            var steps: [ChatStep] = []
            var sid = self.current?.serverID
            var finished = false
            do {
                var lastFlush = Date.distantPast
                for try await ev in client.chat(body) {
                    switch ev {
                    case .start(let cid, let title, let userMsg, _):
                        sid = cid
                        if self.syncToken == token { self.syncingConversation = cid }
                        self.mutateLocal(localID) { c in
                            c.serverID = cid
                            if let title, !title.isEmpty { c.title = title }
                            if let userMsg, let u = c.messages.lastIndex(where: { $0.role == .user }) { c.messages[u].serverID = userMsg }
                        }
                    case .thinking:
                        self.setSteps(replyID, steps + [ChatStep(tool: "think", query: nil, result: "Thinking…")])
                    case .thought(let t):
                        steps.append(ChatStep(tool: "think", query: nil, result: t)); self.setSteps(replyID, steps)
                    case .search(let q, let tool):
                        steps.append(ChatStep(tool: tool ?? "search", query: q)); self.setSteps(replyID, steps)
                    case .searchResult(let r, let link):
                        if !steps.isEmpty { steps[steps.count - 1].result = r; steps[steps.count - 1].link = link }
                        self.setSteps(replyID, steps)
                    case .token(let t):
                        got += t
                        if Date().timeIntervalSince(lastFlush) > 0.04 { lastFlush = Date(); self.setReply(replyID, text: got) }
                    case .done(_, let reply):
                        finished = true
                        if let reply { self.adoptReply(replyID, reply) } else { self.setReply(replyID, text: got) }
                    case .error(let m):
                        finished = true
                        self.setReply(replyID, text: got, note: m)
                    }
                }
            } catch {
                if let e = error as? SiteError, e.status != 0 {
                    self.account.handle(e)
                    self.setReply(replyID, text: got, note: e.message)
                    finished = true
                }
            }
            if self.syncToken == token {
                self.isGenerating = false
                self.isWaitingForFirstToken = false
                self.genTask = nil
                self.syncingConversation = nil
            }
            if !finished, let sid {
                // The connection dropped; the website finishes and saves the reply anyway.
                self.setReply(replyID, text: got)
                self.followReply(sid: sid)
            } else if !finished {
                self.setReply(replyID, text: got, note: "Lost the connection before the website answered. Pull your chats to check.")
            }
            self.scheduleSave()
            Task { await self.refreshServerChats() }
        }
    }

    /// Re-reads a conversation every 1.5 s while the website is still replying.
    private func followReply(sid: String) {
        reconnecting = true
        Task { [weak self] in
            guard let self else { return }
            for _ in 0..<160 {
                guard let sc = try? await self.account.client.decode(SiteConversation.self, "/api/app/conversation?id=\(sid)", key: "conversation") else {
                    try? await Task.sleep(nanoseconds: 3_000_000_000); continue
                }
                _ = self.upsert(sc)
                if sc.replying != true { break }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
            self.reconnecting = false
        }
    }

    /// Puts a website conversation into the local cache. Returns its local id.
    @discardableResult
    private func upsert(_ sc: SiteConversation) -> UUID {
        let msgs = (sc.messageList ?? []).map { m -> ChatMessage in
            var cm = ChatMessage(role: ChatRole(rawValue: m.role) ?? .assistant, text: m.content)
            cm.serverID = m.id
            cm.versions = m.versions
            cm.steps = m.steps?.map { ChatStep(tool: $0.tool, query: $0.query, result: $0.result, link: $0.link) }
            cm.feedback = m.feedback
            if let ts = m.ts { cm.createdAt = Date(timeIntervalSince1970: ts / 1000) }
            if cm.role == .assistant { cm.modelLabel = (m.model.map(ModelStore.prettyName) ?? "TinyChat") + " · your account" }
            if cm.text.hasPrefix("⚠") { cm.note = "This reply failed on the website. Try again?" }
            return cm
        }.filter { $0.role != .system }
        if let i = conversations.firstIndex(where: { $0.serverID == sc.id }) {
            // Keep local ids for messages that are already on screen, so nothing jumps.
            var merged = msgs
            for k in merged.indices {
                if let old = conversations[i].messages.first(where: { $0.serverID == merged[k].serverID }) { merged[k].id = old.id }
            }
            conversations[i].messages = merged
            if let t = sc.title { conversations[i].title = t }
            conversations[i].readOnly = (sc.kind ?? "chat") != "chat"
            return conversations[i].id
        }
        var c = Conversation()
        c.serverID = sc.id
        c.title = sc.title ?? "Chat"
        c.messages = msgs
        c.readOnly = (sc.kind ?? "chat") != "chat"
        if let u = sc.updated { c.updatedAt = Date(timeIntervalSince1970: u / 1000) }
        conversations.insert(c, at: 0)
        return c.id
    }

    private static func decodeConversation(_ any: Any?) -> SiteConversation? {
        guard let any, let d = try? JSONSerialization.data(withJSONObject: any) else { return nil }
        return try? JSONDecoder().decode(SiteConversation.self, from: d)
    }

    private func adoptReply(_ id: UUID, _ m: SiteMessage) {
        mutateConversation(containing: id) { c in
            guard let i = c.messages.firstIndex(where: { $0.id == id }) else { return }
            c.messages[i].text = m.content
            c.messages[i].serverID = m.id
            c.messages[i].versions = m.versions
            if let st = m.steps { c.messages[i].steps = st.map { ChatStep(tool: $0.tool, query: $0.query, result: $0.result, link: $0.link) } }
            if m.content.hasPrefix("⚠") { c.messages[i].note = "This reply failed on the website. Try again?" }
        }
    }

    private func setSteps(_ id: UUID, _ steps: [ChatStep]) {
        mutateConversation(containing: id) { c in
            if let i = c.messages.firstIndex(where: { $0.id == id }) { c.messages[i].steps = steps }
        }
    }

    private func mutateLocal(_ id: UUID, _ body: (inout Conversation) -> Void) {
        guard let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        body(&conversations[i])
        conversations[i].updatedAt = Date()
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
