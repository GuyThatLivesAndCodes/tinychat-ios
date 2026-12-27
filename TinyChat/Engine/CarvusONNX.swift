import Foundation
import OnnxRuntimeBindings

/// Runs a Carvus model file (format 1) with ONNX Runtime on the CPU.
final class CarvusONNXEvaluator: PositionEvaluator, @unchecked Sendable {
    let name: String
    private let env: ORTEnv
    private let session: ORTSession

    init(modelURL: URL, name: String) throws {
        self.name = name
        env = try ORTEnv(loggingLevel: .warning)
        let options = try ORTSessionOptions()
        try options.setIntraOpNumThreads(2)
        try options.setGraphOptimizationLevel(.all)
        session = try ORTSession(env: env, modelPath: modelURL.path, sessionOptions: options)
    }

    func evaluate(_ positions: [Position]) throws -> [NetOutput] {
        guard !positions.isEmpty else { return [] }
        let legal = positions.map { $0.legalMoves() }
        let per = CarvusCodec.floatsPerPosition
        var planes = [Float](repeating: 0, count: positions.count * per)
        for (i, p) in positions.enumerated() { CarvusCodec.encode(p, legal: legal[i], into: &planes, at: i * per) }

        let data = planes.withUnsafeBufferPointer { NSMutableData(bytes: $0.baseAddress, length: $0.count * MemoryLayout<Float>.size) }
        let shape: [NSNumber] = [NSNumber(value: positions.count), NSNumber(value: CarvusCodec.planes), 8, 8]
        let input = try ORTValue(tensorData: data, elementType: .float, shape: shape)
        let out = try session.run(withInputs: ["planes": input], outputNames: ["policy", "value"], runOptions: nil)
        guard let policyValue = out["policy"], let valueValue = out["value"] else { throw CarvusModelError.badOutput }
        let policy = try policyValue.tensorData() as Data
        let value = try valueValue.tensorData() as Data
        guard policy.count >= positions.count * CarvusCodec.policySize * 4, value.count >= positions.count * 4 else {
            throw CarvusModelError.badOutput
        }

        return policy.withUnsafeBytes { pRaw in
            value.withUnsafeBytes { vRaw in
                let pf = pRaw.bindMemory(to: Float.self), vf = vRaw.bindMemory(to: Float.self)
                return positions.indices.map { i in
                    let slice = UnsafeBufferPointer(rebasing: pf[(i * CarvusCodec.policySize)..<((i + 1) * CarvusCodec.policySize)])
                    return NetOutput(moveProbs: CarvusCodec.legalProbs(legal[i], turn: positions[i].turn, logits: slice),
                                     win: CarvusCodec.sigmoid(Double(vf[i])))
                }
            }
        }
    }
}

enum CarvusModelError: LocalizedError {
    case badOutput, notCarvus
    var errorDescription: String? {
        switch self {
        case .badOutput: return "The model's outputs aren't the Carvus format (policy 4168, value)."
        case .notCarvus: return "This doesn't look like a Carvus model."
        }
    }
}

/// Which model is loaded and whether it passed the spec's test positions.
struct CarvusModelInfo: Equatable {
    enum Source: Equatable { case none, bundled, imported }
    var source: Source = .none
    var fileName = ""
    var sizeBytes: Int64 = 0
    /// nil = not checked yet; otherwise the result of the self-test.
    var check: CheckResult?
    var error: String?

    enum CheckResult: Equatable { case passed(Int), failed(String) }

    static let none = CarvusModelInfo()
}

enum CarvusModelFiles {
    static let bundledName = "carvus-v1"

    /// Imported models replace the bundled sample.
    static var importedURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Carvus", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("carvus.onnx")
    }

    static var bundledURL: URL? { Bundle.main.url(forResource: bundledName, withExtension: "onnx") }

    /// Reference numbers from the Carvus thread's test vectors: FEN, top move, its probability, value for the side to move.
    typealias Vector = (fen: String, top: String, prob: Double, value: Double)
    static let v1Vectors: [Vector] = [
        ("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", "e2e4", 0.6362, 0.51684),
        ("rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2", "g1f3", 0.6926, 0.5186),
        ("r1bqkbnr/pppp1ppp/2n5/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R b KQkq - 3 3", "f8c5", 0.3333, 0.47894),
        ("rnbqkbnr/ppp1p1pp/8/3pPp2/8/8/PPPP1PPP/RNBQKBNR w KQkq f6 0 3", "d2d4", 0.5482, 0.53124),
        ("r3k2r/pppq1ppp/2npbn2/2b1p3/2B1P3/2NPBN2/PPPQ1PPP/R3K2R w KQkq - 6 8", "c4e6", 0.2301, 0.52343),
        ("6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1", "d1d8", 0.7241, 0.99232),
        ("8/P7/8/8/8/8/6kp/K7 w - - 0 1", "a7a8q", 0.9795, 0.79612),
        ("8/8/8/4k3/8/8/2p5/4K3 b - - 0 1", "c2c1q", 0.9197, 0.99786),
        ("r1b1k2r/ppppqppp/2n2n2/2b1p3/2B1P3/2N2N2/PPPP1PPP/R1BQ1RK1 b kq - 7 6", "e8g8", 0.4156, 0.46569),
        ("4r1k1/pp3ppp/8/3q4/8/1P3Q2/P4PPP/4R1K1 w - - 0 25", "e1e8", 0.9082, 0.95141),
    ]
    static let sampleVectors: [Vector] = [
        ("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", "e2e4", 0.6911, 0.52973),
        ("rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2", "g1f3", 0.6244, 0.52764),
        ("r1bqkbnr/pppp1ppp/2n5/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R b KQkq - 3 3", "f8c5", 0.3524, 0.50779),
        ("rnbqkbnr/ppp1p1pp/8/3pPp2/8/8/PPPP1PPP/RNBQKBNR w KQkq f6 0 3", "d2d4", 0.4751, 0.5386),
        ("r3k2r/pppq1ppp/2npbn2/2b1p3/2B1P3/2NPBN2/PPPQ1PPP/R3K2R w KQkq - 6 8", "c4e6", 0.5085, 0.50737),
        ("6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1", "d1d8", 0.5168, 0.93714),
        ("8/P7/8/8/8/8/6kp/K7 w - - 0 1", "a7a8q", 0.9781, 0.47404),
        ("8/8/8/4k3/8/8/2p5/4K3 b - - 0 1", "c2c1q", 0.6119, 0.98076),
        ("r1b1k2r/ppppqppp/2n2n2/2b1p3/2B1P3/2N2N2/PPPP1PPP/R1BQ1RK1 b kq - 7 6", "d7d6", 0.3781, 0.51223),
        ("4r1k1/pp3ppp/8/3q4/8/1P3Q2/P4PPP/4R1K1 w - - 0 25", "f3d5", 0.968, 0.64104),
    ]

    /// Runs the test positions. A model that matches a known set (v1 or the sample) within 0.002 passes fully.
    /// Other files (a newer training run) only need the right shapes and legal-move probabilities, unless `strict`.
    static func selfTest(_ e: PositionEvaluator, strict: Bool) -> CarvusModelInfo.CheckResult {
        let fens = v1Vectors.map(\.fen)
        let positions = fens.compactMap { Position(fen: $0) }
        guard let outs = try? e.evaluate(positions), outs.count == positions.count else { return .failed("The model didn't run.") }
        for (i, o) in outs.enumerated() {
            let legal = Set(positions[i].legalMoves())
            guard Set(o.moveProbs.keys) == legal, abs(o.moveProbs.values.reduce(0, +) - 1) < 1e-3, (0...1).contains(o.win) else {
                return .failed("Move probabilities don't line up with the legal moves.")
            }
        }
        func matches(_ set: [Vector]) -> Bool {
            set.enumerated().allSatisfy { i, v in
                guard i < fens.count, v.fen == fens[i], let top = outs[i].moveProbs.max(by: { $0.value < $1.value }) else { return false }
                return top.key.uci == v.top && abs(top.value - v.prob) < 0.002 && abs(outs[i].win - v.value) < 0.002
            }
        }
        if matches(v1Vectors) || matches(sampleVectors) { return .passed(positions.count) }
        return strict ? .failed("The numbers don't match the reference test positions.") : .passed(positions.count)
    }
}
