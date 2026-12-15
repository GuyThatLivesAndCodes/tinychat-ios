import Foundation

/// A GGUF model that can live on the phone.
struct LocalModel: Identifiable, Codable, Hashable, Sendable {
    var id: String              // stable key, also the file name stem
    var name: String            // "TinyChat V14.1"
    var blurb: String
    var params: String          // "107M"
    var sizeBytes: Int64
    var downloadURL: URL?       // nil for imported files
    var fileName: String

    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

enum ModelCatalog {
    /// Models offered for download. Add new versions here (or via "Add from link" in the app).
    static let featured: [LocalModel] = [
        LocalModel(
            id: "tinychat-v14.1-q8_0",
            name: "TinyChat V14.1",
            blurb: "The newest one. Best at facts, math and owning its mistakes.",
            params: "107M",
            sizeBytes: 114_000_000,
            downloadURL: URL(string: "https://huggingface.co/GuyThatLives/TinyChat-V14/resolve/main/tinychat-v14.1-q8_0.gguf"),
            fileName: "tinychat-v14.1-q8_0.gguf"
        )
    ]
}
