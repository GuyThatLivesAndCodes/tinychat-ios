import Foundation
import Security

// The website's app API (APP_API.md, "api": 1). Account, synced chat, games, saved games.

enum SiteAPI {
    static let knownVersion = 1
    static let base = URL(string: "https://guythatlives.net")!
}

// MARK: - Keychain (the token never goes to UserDefaults or files)

enum Keychain {
    private static let service = "net.guythatlives.tinychat"
    private static let account = "app-token"

    static func load() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ token: String) {
        delete()
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecValueData as String: Data(token.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func delete() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}

// MARK: - Errors

struct SiteError: LocalizedError, @unchecked Sendable {
    var status: Int
    var message: String
    var needsAuth = false
    /// The raw body, for 409 stale saves (holds the newer game).
    var body: [String: Any] = [:]

    var errorDescription: String? { message }

    /// A dead token: forget it and show sign-in.
    var isAuth: Bool { status == 401 }

    static func offline(_ error: Error) -> SiteError {
        SiteError(status: 0, message: "Can't reach guythatlives.net right now. Check your connection and try again.")
    }
}

// MARK: - Types

struct SiteUser: Codable, Equatable, Sendable {
    var id: String
    var email: String?
    var name: String?
    var totpEnabled: Bool?
    var isAdmin: Bool?

    var displayName: String {
        if let n = name, !n.isEmpty { return n }
        return email ?? "You"
    }
}

struct SiteChatModel: Codable, Hashable, Sendable, Identifiable {
    var file: String
    var name: String
    var tagline: String?
    var note: String?
    var size: String?
    var search: Bool?
    var effort: Bool?
    var featured: Bool?
    var legacy: Bool?
    var state: String?
    var id: String { file }
}

struct SiteRange: Codable, Hashable, Sendable {
    var min: Double
    var max: Double
    var `default`: Double
}

struct SiteGameModel: Codable, Hashable, Sendable, Identifiable {
    var file: String
    var name: String
    var version: String?
    var url: String?
    var bytes: Int64?
    var settings: SiteGameSettings?
    var id: String { file + (version ?? "") }
}

struct SiteGameSettings: Codable, Hashable, Sendable {
    var min: Double?
    var max: Double?
    var target: Double?
    var feels: [String]?
    var feel: String?
}

struct SiteGameEntry: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var title: String?
    var ready: Bool
    var page: String?
    var serverMoves: Bool?
    var models: [SiteGameModel]?
}

struct SiteConfig: Codable, Equatable, Sendable {
    struct Chat: Codable, Equatable, Sendable {
        var models: [SiteChatModel]
        var defaultModel: String?
        var efforts: [String]?
        var temperature: SiteRange?
        var maxTokens: SiteRange?
        var maxMessage: Int?
        var maxConversations: Int?
    }
    struct Site: Codable, Equatable, Sendable { var name: String?; var version: String? }
    var api: Int
    var site: Site?
    var user: SiteUser?
    var chat: Chat
    var games: [SiteGameEntry]
    var maxGames: Int?

    var chess: SiteGameEntry? { games.first { $0.id == "chess" } }
}

struct SiteStep: Codable, Hashable, Sendable {
    var tool: String?
    var query: String?
    var result: String?
    var link: String?
}

struct SiteMessage: Codable, Hashable, Sendable {
    var id: String
    var role: String
    var content: String
    var ts: Double?
    var edited: Bool?
    var feedback: String?
    var steps: [SiteStep]?
    var versions: [String]?
    var model: String?
}

struct SiteConversation: Codable, Sendable {
    var id: String
    var title: String?
    var kind: String?
    var model: String?
    var updated: Double?
    var created: Double?
    var replying: Bool?
    var preview: String?
    /// A count in the list, the messages when opened. Decoded separately.
    var messageList: [SiteMessage]?
    var messageCount: Int?

    enum CodingKeys: String, CodingKey { case id, title, kind, model, updated, created, replying, preview, messages, updatedAt, createdAt }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try? c.decode(String.self, forKey: .title)
        kind = try? c.decode(String.self, forKey: .kind)
        model = try? c.decode(String.self, forKey: .model)
        updated = (try? c.decode(Double.self, forKey: .updated)) ?? (try? c.decode(Double.self, forKey: .updatedAt))
        created = (try? c.decode(Double.self, forKey: .created)) ?? (try? c.decode(Double.self, forKey: .createdAt))
        replying = try? c.decode(Bool.self, forKey: .replying)
        preview = (try? c.decode(String.self, forKey: .preview))
            ?? (try? c.decode(SiteMessage.self, forKey: .preview))?.content
        messageList = try? c.decode([SiteMessage].self, forKey: .messages)
        messageCount = try? c.decode(Int.self, forKey: .messages)
    }

    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(title, forKey: .title)
    }
}

/// One server-sent event from POST /api/app/chat.
enum SiteChatEvent: Sendable {
    case start(conversationID: String, title: String?, userMessageID: String?, replyID: String?)
    case thinking
    case thought(String)
    case search(query: String, tool: String?)
    case searchResult(result: String, link: String?)
    case token(String)
    case done(stopped: Bool, reply: SiteMessage?)
    case error(String)
}

// MARK: - Client

struct SiteClient: Sendable {
    var token: String?
    var base: URL = SiteAPI.base

    private func request(_ path: String, method: String, body: [String: Any]?) throws -> URLRequest {
        var comps = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        if let q = path.firstIndex(of: "?") {
            comps.path = String(path[..<q])
            comps.percentEncodedQuery = String(path[path.index(after: q)...])
        } else {
            comps.path = path
        }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return req
    }

    /// JSON in, JSON object out. Retries 5xx after 2, 5 and 15 seconds when `retry` is on.
    func json(_ path: String, method: String = "GET", body: [String: Any]? = nil, retry: Bool = true) async throws -> [String: Any] {
        let req = try request(path, method: method, body: method == "GET" ? nil : (body ?? [:]))
        let waits: [UInt64] = retry ? [2, 5, 15] : []
        var attempt = 0
        while true {
            let data: Data, resp: URLResponse
            do { (data, resp) = try await URLSession.shared.data(for: req) } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                throw SiteError.offline(error)
            }
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            if (200..<300).contains(status) { return obj }
            if status >= 500, attempt < waits.count {
                try await Task.sleep(nanoseconds: waits[attempt] * 1_000_000_000)
                attempt += 1
                continue
            }
            throw Self.error(status: status, obj: obj, data: data)
        }
    }

    func decode<T: Decodable>(_ type: T.Type, _ path: String, key: String? = nil, method: String = "GET", body: [String: Any]? = nil) async throws -> T {
        let obj = try await json(path, method: method, body: body)
        let value: Any = key.map { obj[$0] ?? NSNull() } ?? obj
        let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
        do { return try JSONDecoder().decode(T.self, from: data) } catch {
            throw SiteError(status: 0, message: "The website sent something the app couldn't read.")
        }
    }

    static func error(status: Int, obj: [String: Any], data: Data) -> SiteError {
        var msg = obj["error"] as? String
        if msg == nil, let e = obj["error"] as? [String: Any] { msg = e["message"] as? String }
        let fallback: String
        switch status {
        case 401: fallback = "Please sign in again."
        case 403: fallback = "That can only be done on the website."
        case 404: fallback = "That isn't there anymore."
        case 429: fallback = "Too many tries. Wait a little and try again."
        case 500...: fallback = "The website is restarting or busy. Try again in a moment."
        default: fallback = "The website said no (\(status))."
        }
        return SiteError(status: status, message: msg ?? fallback, needsAuth: obj["needsAuth"] as? Bool ?? false, body: obj)
    }

    // MARK: Chat stream

    /// Streams POST /api/app/chat. Never retried on its own: the message may already be saved.
    func chat(_ body: [String: Any]) -> AsyncThrowingStream<SiteChatEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var req = try request("/api/app/chat", method: "POST", body: body)
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    req.timeoutInterval = 90
                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    if !(200..<300).contains(status) {
                        var raw = Data()
                        for try await b in bytes { raw.append(b); if raw.count > 8000 { break } }
                        let obj = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] ?? [:]
                        throw Self.error(status: status, obj: obj, data: raw)
                    }
                    // `lines` decodes UTF-8 as a stream and handles events split across chunks.
                    var ended = false
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data:") else { continue }   // ":" keep-alives and blank lines
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        guard let ev = Self.parse(payload) else { continue }
                        continuation.yield(ev)
                        if case .done = ev { ended = true; break }
                        if case .error = ev { ended = true; break }
                    }
                    if !ended { throw SiteError(status: 0, message: "lost") }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func parse(_ payload: String) -> SiteChatEvent? {
        guard let data = payload.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let type = o["type"] as? String else { return nil }
        switch type {
        case "start":
            let c = o["conversation"] as? [String: Any]
            let m = o["message"] as? [String: Any]
            return .start(conversationID: c?["id"] as? String ?? "", title: c?["title"] as? String,
                          userMessageID: m?["id"] as? String, replyID: o["reply"] as? String)
        case "thinking": return .thinking
        case "thought": return .thought(o["text"] as? String ?? "")
        case "search": return .search(query: o["query"] as? String ?? "", tool: o["tool"] as? String)
        case "search_result": return .searchResult(result: o["result"] as? String ?? "", link: o["link"] as? String)
        case "token": return .token(o["text"] as? String ?? "")
        case "done":
            var reply: SiteMessage?
            if let r = o["reply"], let d = try? JSONSerialization.data(withJSONObject: r) { reply = try? JSONDecoder().decode(SiteMessage.self, from: d) }
            return .done(stopped: o["stopped"] as? Bool ?? false, reply: reply)
        case "error": return .error(o["message"] as? String ?? "Something went wrong.")
        default: return nil
        }
    }
}
