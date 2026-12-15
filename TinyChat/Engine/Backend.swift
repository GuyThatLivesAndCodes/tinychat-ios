import Foundation

/// One place that turns "this model + these turns" into a stream of text, on-device or online.
enum Backend {
    static func stream(target: ModelTarget, turns: [ChatTurn], settings: GenerationSettings,
                       models: ModelStore, remote: RemoteConfig) async throws -> AsyncThrowingStream<String, Error> {
        switch target {
        case .local(let id):
            guard let model = models.model(id: id), models.isInstalled(model) else { throw LlamaError.notLoaded }
            let path = models.fileURL(for: model).path
            if LlamaRunner.shared.loadedPath != path {
                try await LlamaRunner.shared.load(path: path)
            }
            return LlamaRunner.shared.generate(turns: turns, settings: settings)
        case .online(let id):
            return RemoteClientFactory.make(remote).streamReply(model: id, turns: turns, settings: settings)
        }
    }
}
