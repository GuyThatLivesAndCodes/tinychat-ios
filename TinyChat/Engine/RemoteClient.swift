import Foundation

/// Anything that can talk to a TinyChat server. The real website client plugs in here.
protocol RemoteChatClient: Sendable {
    /// Models the server offers (id + display name).
    func listModels() async throws -> [RemoteModel]
    /// Streams the reply text as it arrives.
    func streamReply(model: String, turns: [ChatTurn], settings: GenerationSettings) -> AsyncThrowingStream<String, Error>
}

struct RemoteModel: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var sizeBytes: Int64?
    // From the website's app config (nil when the list came from /v1/models).
    var file: String?
    var tagline: String?
    var sizeText: String?
    var featured: Bool?
    var legacy: Bool?
    var search: Bool?
    var effort: Bool?
    var state: String?

    init(id: String, name: String, sizeBytes: Int64? = nil) {
        self.id = id; self.name = name; self.sizeBytes = sizeBytes
    }

    init(site m: SiteChatModel) {
        id = m.file.hasSuffix(".gguf") ? String(m.file.dropLast(5)) : m.file
        name = m.name
        file = m.file
        tagline = m.tagline
        sizeText = m.size
        featured = m.featured
        legacy = m.legacy
        search = m.search
        effort = m.effort
        state = m.state
    }
}

struct RemoteConfig: Codable, Equatable, Sendable {
    static let defaultBaseURL = "https://guythatlives.net"

    /// The TinyChat website. Its OpenAI-compatible API lives under /v1 and needs no key.
    var baseURL: String = RemoteConfig.defaultBaseURL
    var apiKey: String = ""
    /// Model id = the GGUF filename without .gguf. Empty means "pick the newest TinyChat".
    var model: String = ""

    var isConfigured: Bool { URL(string: baseURL)?.host != nil }
}

enum RemoteError: LocalizedError {
    case notConfigured
    case badStatus(Int, String)
    case badResponse
    case server(String)
    case noModels

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Online mode isn't set up yet. Add the server address in Models."
        case .badStatus(let code, let body): return "The website said no (\(code)). \(RemoteError.message(from: body))"
        case .badResponse: return "The website sent something I couldn't read."
        case .server(let msg): return "The website hit a snag: \(msg)"
        case .noModels: return "The website doesn't have any models up right now."
        }
    }

    /// Pulls `error.message` out of an OpenAI-style error body when there is one.
    static func message(from body: String) -> String {
        if let data = body.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
            return msg
        }
        return String(body.prefix(140))
    }
}

/// Talks to the TinyChat website's public API (lib/openai-api.js on the site):
/// `GET /v1/models`, `POST /v1/chat/completions` with `stream: true` (server-sent events, ends with [DONE]).
/// No key needed. The server reads temperature, top_p, top_k, repeat_penalty and max_tokens,
/// and answers thinking models (V10+) at Low effort with no tools.
struct TinyChatWebClient: RemoteChatClient {
    let config: RemoteConfig

    private func url(_ path: String) throws -> URL {
        guard config.isConfigured, var base = URL(string: config.baseURL) else { throw RemoteError.notConfigured }
        if base.path.hasSuffix("/") { base.deleteLastPathComponent() }
        return base.appendingPathComponent(path)
    }

    private func request(_ path: String, method: String = "GET") throws -> URLRequest {
        var req = URLRequest(url: try url(path))
        req.httpMethod = method
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.apiKey.isEmpty {
            req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    func listModels() async throws -> [RemoteModel] {
        struct Resp: Decodable { struct M: Decodable { let id: String; let size_bytes: Int64? }; let data: [M] }
        var req = try request("v1/models")
        req.timeoutInterval = 20
        let (data, resp) = try await URLSession.shared.data(for: req)
        try check(resp, data)
        guard let decoded = try? JSONDecoder().decode(Resp.self, from: data) else { throw RemoteError.badResponse }
        return decoded.data.map { RemoteModel(id: $0.id, name: ModelStore.prettyName($0.id), sizeBytes: $0.size_bytes) }
    }

    func streamReply(model: String, turns: [ChatTurn], settings: GenerationSettings) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var req = try request("v1/chat/completions", method: "POST")
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let body: [String: Any] = [
                        "model": model,
                        "stream": true,
                        "stream_options": ["include_usage": false],
                        "temperature": settings.temperature,
                        "top_p": settings.topP,
                        "top_k": settings.topK,
                        "repeat_penalty": settings.repeatPenalty,
                        "max_tokens": settings.maxReplyTokens,
                        "messages": turns.map { ["role": $0.role.rawValue, "content": $0.text] }
                    ]
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        var text = ""
                        for try await line in bytes.lines { text += line; if text.count > 2000 { break } }
                        throw RemoteError.badStatus(http.statusCode, text)
                    }
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        if let msg = Self.errorText(payload) { throw RemoteError.server(msg) }
                        if let piece = Self.deltaText(payload), !piece.isEmpty { continuation.yield(piece) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func errorText(_ json: String) -> String? {
        guard json.contains("\"error\""), let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let err = obj["error"] as? [String: Any] else { return nil }
        return (err["message"] as? String) ?? "unknown error"
    }

    private static func deltaText(_ json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (obj["choices"] as? [[String: Any]])?.first else { return nil }
        if let delta = choice["delta"] as? [String: Any], let c = delta["content"] as? String { return c }
        if let msg = choice["message"] as? [String: Any], let c = msg["content"] as? String { return c }
        return choice["text"] as? String
    }

    private func check(_ resp: URLResponse, _ data: Data) throws {
        guard let http = resp as? HTTPURLResponse else { throw RemoteError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw RemoteError.badStatus(http.statusCode, String(decoding: data.prefix(2000), as: UTF8.self))
        }
    }
}

enum RemoteClientFactory {
    static func make(_ config: RemoteConfig) -> RemoteChatClient {
        TinyChatWebClient(config: config)
    }
}

extension RemoteModel {
    /// Rough "newest TinyChat first" order: tinychat-v14.1 > v13b > v12.3 > anything else.
    static func preferred(_ list: [RemoteModel]) -> RemoteModel? {
        func version(_ id: String) -> [Int] {
            let low = id.lowercased()
            guard let r = low.range(of: #"tinychat-v(\d+)(?:\.(\d+))?"#, options: .regularExpression) else { return [] }
            let digits = low[r].dropFirst("tinychat-v".count).split(separator: ".").compactMap { Int($0.prefix { $0.isNumber }) }
            return digits
        }
        let chat = list.filter { !version($0.id).isEmpty }
        let pool = chat.isEmpty ? list : chat
        return pool.max { a, b in
            let va = version(a.id), vb = version(b.id)
            if va != vb { return va.lexicographicallyPrecedes(vb) }
            // Same version: prefer the plain chat build over "pretrain"/"base" files.
            return a.id.contains("pretrain") && !b.id.contains("pretrain")
        }
    }
}
