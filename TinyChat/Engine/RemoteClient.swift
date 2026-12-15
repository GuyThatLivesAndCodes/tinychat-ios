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
}

struct RemoteConfig: Codable, Equatable, Sendable {
    /// e.g. https://tinychat.example.com  (placeholder until the website source is wired in)
    var baseURL: String = ""
    var apiKey: String = ""
    var model: String = "tinychat-v14.1"

    var isConfigured: Bool { URL(string: baseURL)?.host != nil }
}

enum RemoteError: LocalizedError {
    case notConfigured
    case badStatus(Int, String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Online mode isn't set up yet. Add the server address in Settings."
        case .badStatus(let code, let body): return "The server said no (\(code)). \(body.prefix(140))"
        case .badResponse: return "The server sent something I couldn't read."
        }
    }
}

/// Placeholder client that speaks the common OpenAI-style API
/// (`GET /v1/models`, `POST /v1/chat/completions` with `stream: true`, server-sent events).
/// When the TinyChat website source arrives, either adjust the paths/fields here
/// or add a `TinyChatWebClient` conforming to `RemoteChatClient` and return it from `RemoteClientFactory`.
struct OpenAIStyleClient: RemoteChatClient {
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
        struct Resp: Decodable { struct M: Decodable { let id: String }; let data: [M] }
        let (data, resp) = try await URLSession.shared.data(for: try request("v1/models"))
        try check(resp, data)
        let decoded = try JSONDecoder().decode(Resp.self, from: data)
        return decoded.data.map { RemoteModel(id: $0.id, name: $0.id) }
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
                        for try await line in bytes.lines { text += line; if text.count > 400 { break } }
                        throw RemoteError.badStatus(http.statusCode, text)
                    }
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        if let piece = Self.deltaText(payload) { continuation.yield(piece) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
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
            throw RemoteError.badStatus(http.statusCode, String(decoding: data.prefix(400), as: UTF8.self))
        }
    }
}

enum RemoteClientFactory {
    static func make(_ config: RemoteConfig) -> RemoteChatClient {
        OpenAIStyleClient(config: config)
    }
}
