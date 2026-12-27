import Foundation

enum ChatRole: String, Codable, Sendable {
    case system, user, assistant
}

struct ChatMessage: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var role: ChatRole
    var text: String
    var createdAt = Date()
    /// Which model wrote it (assistant only), e.g. "V14.1 · on device".
    var modelLabel: String?
    /// Set when generation failed or was cut short.
    var note: String?
    // Synced with the website (nil for chats kept only on this phone).
    var serverID: String?
    /// Ids of every version of this message (itself included).
    var versions: [String]?
    /// Thoughts, calculations and searches behind a reply.
    var steps: [ChatStep]?
    var feedback: String?
}

/// A thought, calculation or search behind a reply (from the website).
struct ChatStep: Codable, Hashable, Sendable {
    var tool: String?
    var query: String?
    var result: String?
    var link: String?
}

struct Conversation: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var title: String = "New chat"
    var messages: [ChatMessage] = []
    var createdAt = Date()
    var updatedAt = Date()
    /// The website's id when this chat lives on your account.
    var serverID: String?
    /// Made in the website's Custom mode: shown read-only.
    var readOnly: Bool?

    var preview: String {
        messages.last(where: { $0.role != .system })?.text
            .replacingOccurrences(of: "\n", with: " ") ?? "Nothing here yet"
    }

    mutating func autoTitle() {
        guard title == "New chat", let first = messages.first(where: { $0.role == .user }) else { return }
        let clean = first.text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        title = clean.count > 40 ? String(clean.prefix(40)).trimmingCharacters(in: .whitespaces) + "…" : clean
    }
}

/// One turn handed to a backend (local or remote).
struct ChatTurn: Codable, Sendable, Hashable {
    var role: ChatRole
    var text: String
}

struct GenerationSettings: Codable, Equatable, Sendable {
    var temperature: Double = 0.8
    var topK: Int = 40
    var topP: Double = 0.95
    var repeatPenalty: Double = 1.1
    var maxReplyTokens: Int = 320
    var systemPrompt: String = ""
}
