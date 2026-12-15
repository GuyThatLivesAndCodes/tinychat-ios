import Foundation
import Observation

/// Keeps track of GGUF files on the phone and downloads new ones.
@Observable
final class ModelStore: NSObject, URLSessionDownloadDelegate {
    enum DownloadState: Equatable {
        case downloading(progress: Double, received: Int64, total: Int64)
        case failed(String)
    }

    private(set) var models: [LocalModel] = []
    private(set) var downloads: [String: DownloadState] = [:]
    /// Bumped whenever files appear or vanish, so views re-check `isInstalled`.
    private(set) var revision = 0

    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var taskToModel: [Int: String] = [:]
    @ObservationIgnored private var session: URLSession!

    static let folder: URL = {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static let listURL = folder.appendingPathComponent(".models.json")

    override init() {
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 60 * 60
        cfg.waitsForConnectivity = true
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
        load()
    }

    // MARK: Queries

    func fileURL(for model: LocalModel) -> URL { Self.folder.appendingPathComponent(model.fileName) }

    func isInstalled(_ model: LocalModel) -> Bool {
        _ = revision
        return FileManager.default.fileExists(atPath: fileURL(for: model).path)
    }

    var installed: [LocalModel] { models.filter(isInstalled) }

    func model(id: String?) -> LocalModel? { models.first { $0.id == id } }

    // MARK: Download

    func download(_ model: LocalModel) {
        guard let url = model.downloadURL, tasks[model.id] == nil else { return }
        let task = session.downloadTask(with: url)
        tasks[model.id] = task
        taskToModel[task.taskIdentifier] = model.id
        downloads[model.id] = .downloading(progress: 0, received: 0, total: model.sizeBytes)
        task.resume()
    }

    func cancelDownload(_ model: LocalModel) {
        tasks[model.id]?.cancel()
        tasks[model.id] = nil
        downloads[model.id] = nil
    }

    func delete(_ model: LocalModel) {
        try? FileManager.default.removeItem(at: fileURL(for: model))
        revision += 1
        if model.downloadURL == nil || !ModelCatalog.featured.contains(where: { $0.id == model.id }) {
            models.removeAll { $0.id == model.id }
            save()
        }
    }

    /// Adds a model from any direct GGUF link (Hugging Face "resolve" links work).
    @discardableResult
    func addLink(_ raw: String, name: String) -> LocalModel? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Turn a Hugging Face page link into a download link.
        text = text.replacingOccurrences(of: "/blob/", with: "/resolve/")
        guard let url = URL(string: text), url.scheme?.hasPrefix("http") == true,
              url.pathExtension.lowercased() == "gguf" else { return nil }
        let file = url.lastPathComponent
        let id = (file as NSString).deletingPathExtension
        if let existing = models.first(where: { $0.id == id }) { return existing }
        let model = LocalModel(id: id, name: name.isEmpty ? Self.prettyName(id) : name,
                               blurb: "Added from a link.", params: "?", sizeBytes: 0,
                               downloadURL: url, fileName: file)
        models.append(model)
        save()
        return model
    }

    /// Copies a GGUF picked from the Files app.
    func importFile(at source: URL) throws -> LocalModel {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let file = source.lastPathComponent
        let dest = Self.folder.appendingPathComponent(file)
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        try FileManager.default.copyItem(at: source, to: dest)
        revision += 1
        return registerLocalFile(dest)
    }

    // MARK: URLSessionDownloadDelegate (delegate queue is main)

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = taskToModel[downloadTask.taskIdentifier] else { return }
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : (model(id: id)?.sizeBytes ?? 0)
        let p = total > 0 ? Double(totalBytesWritten) / Double(total) : 0
        downloads[id] = .downloading(progress: min(1, p), received: totalBytesWritten, total: total)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = taskToModel[downloadTask.taskIdentifier], let model = model(id: id) else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            downloads[id] = .failed("Server said \(http.statusCode)")
            return
        }
        let dest = fileURL(for: model)
        do {
            if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
            try FileManager.default.moveItem(at: location, to: dest)
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            var d = dest; try? d.setResourceValues(values)
            if let size = try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int64,
               let idx = models.firstIndex(where: { $0.id == id }) {
                models[idx].sizeBytes = size
                save()
            }
            downloads[id] = nil
            revision += 1
        } catch {
            downloads[id] = .failed(error.localizedDescription)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = taskToModel.removeValue(forKey: task.taskIdentifier) else { return }
        tasks[id] = nil
        if let error = error as NSError? {
            downloads[id] = error.code == NSURLErrorCancelled ? nil : .failed(error.localizedDescription)
        }
    }

    // MARK: Persistence

    private func load() {
        var list = ModelCatalog.featured
        if let data = try? Data(contentsOf: Self.listURL),
           let saved = try? JSONDecoder().decode([LocalModel].self, from: data) {
            for m in saved where !list.contains(where: { $0.id == m.id }) { list.append(m) }
        }
        models = list
        // Pick up any GGUF dropped into the folder through the Files app / Finder.
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.pathExtension.lowercased() == "gguf" && !models.contains(where: { $0.fileName == f.lastPathComponent }) {
            registerLocalFile(f)
        }
    }

    func rescan() { load(); revision += 1 }

    @discardableResult
    private func registerLocalFile(_ url: URL) -> LocalModel {
        let file = url.lastPathComponent
        if let existing = models.first(where: { $0.fileName == file }) { return existing }
        let id = (file as NSString).deletingPathExtension
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        let model = LocalModel(id: id, name: Self.prettyName(id), blurb: "Imported from Files.",
                               params: "?", sizeBytes: size, downloadURL: nil, fileName: file)
        models.append(model)
        save()
        return model
    }

    private func save() {
        let extra = models.filter { m in !ModelCatalog.featured.contains(where: { $0.id == m.id }) }
        if let data = try? JSONEncoder().encode(extra) { try? data.write(to: Self.listURL, options: .atomic) }
    }

    /// "tinychat-v13b-parvus-q8_0" -> "TinyChat V13b Parvus"
    static func prettyName(_ id: String) -> String {
        var parts = id.split(separator: "-").map(String.init)
        parts.removeAll { $0.lowercased().hasPrefix("q") && $0.contains("_") }
        return parts.map { p in
            if p.lowercased() == "tinychat" { return "TinyChat" }
            if p.first == "v" || p.first == "V", p.dropFirst().first?.isNumber == true { return "V" + p.dropFirst() }
            return p.prefix(1).uppercased() + p.dropFirst()
        }.joined(separator: " ")
    }
}
