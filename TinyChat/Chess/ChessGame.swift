import Foundation

enum GameResult: String, Codable, Sendable {
    case whiteWins, blackWins, draw

    var score: String { self == .whiteWins ? "1-0" : self == .blackWins ? "0-1" : "½-½" }
}

enum EndReason: String, Codable, Sendable {
    case checkmate, stalemate, repetition, fiftyMove, insufficient, resigned

    var label: String {
        switch self {
        case .checkmate: return "Checkmate"
        case .stalemate: return "Stalemate"
        case .repetition: return "Threefold repetition"
        case .fiftyMove: return "50-move rule"
        case .insufficient: return "Not enough material"
        case .resigned: return "Resigned"
        }
    }
}

/// How good a move was, judged by how much winning chance it gave away versus the best move.
enum MoveRating: String, Codable, Sendable, CaseIterable {
    case best, excellent, good, inaccuracy, mistake, blunder, miss, only

    var symbol: String {
        switch self {
        case .best: return "★"
        case .excellent: return "!"
        case .good: return "✓"
        case .inaccuracy: return "?!"
        case .mistake: return "?"
        case .blunder: return "??"
        case .miss: return "✕"
        case .only: return "□"
        }
    }

    var label: String {
        switch self {
        case .best: return "Best"
        case .excellent: return "Excellent"
        case .good: return "Good"
        case .inaccuracy: return "Inaccuracy"
        case .mistake: return "Mistake"
        case .blunder: return "Blunder"
        case .miss: return "Miss"
        case .only: return "Only move"
        }
    }

    var isBad: Bool { self == .inaccuracy || self == .mistake || self == .blunder || self == .miss }
}

struct RatedMove: Codable, Hashable, Sendable {
    var rating: MoveRating
    /// Winning chance lost, 0...1, from the mover's side.
    var loss: Double
    /// Best move by the analysis, in SAN, when it differs.
    var bestSAN: String?
}

/// Carvus's analysis of one position in a game (final depth).
struct PosEval: Codable, Hashable, Sendable {
    /// Expected score for White, 0...1.
    var white: Double
    /// Best move found (UCI).
    var best: String?
    var legalCount: Int
}

/// A Carvus version on the website, playing from the server instead of this phone.
struct CarvusServerModel: Codable, Hashable, Sendable {
    var file: String
    var name: String
    var version: String?
}

struct CarvusGameSettings: Codable, Hashable, Sendable {
    /// Winning chance Carvus aims for (0.5 = dead level). PC default is 0.58.
    var target: Double = 0.58
    /// From this full move on, Carvus plays to win. nil = never.
    var playToWinFrom: Int?
    var playerColor: PieceColor = .white
    /// nil = Carvus runs on this phone.
    var server: CarvusServerModel?
    var temperature = 0.7
}

/// One saved game. Everything needed to replay, review and re-rate it.
struct ChessGameRecord: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var createdAt = Date()
    var updatedAt = Date()
    var startFEN = Position.startFEN
    var moves: [String] = []          // UCI
    var sans: [String] = []
    var settings = CarvusGameSettings()
    var result: GameResult?
    var reason: EndReason?
    var notes = ""
    var title = ""
    /// Per ply; nil until rated.
    var ratings: [RatedMove?] = []
    /// Analysis of every position, index 0 = start, k = after k plies.
    var posEvals: [PosEval?] = []
    /// Ratings formula version, so old games can be re-rated if it changes.
    var eloV = CarvusRatings.version

    /// White's expected score after each ply (for the review graph).
    var evals: [Double?] {
        moves.indices.map { $0 + 1 < posEvals.count ? posEvals[$0 + 1]?.white : nil }
    }
    var engineName = ""
    var eloPlayer: Int?
    var eloCarvus: Int?
    var accuracyPlayer: Double?
    var accuracyCarvus: Double?
    /// Your moves that counted toward accuracy (forced moves skipped).
    var playerMovesRated = 0
    // Saved-games library on the website (shared with guythatlives.net).
    /// When each move was made (ms since 1970).
    var times: [Double] = []
    /// How long Carvus thought for each of its moves (nil for yours).
    var thinkMs: [Double?] = []
    var takebacks = 0
    var star = false
    /// Changed here and not yet saved to your account.
    var needsUpload = true
    /// The website's copy as last saved, so fields this app doesn't know are sent back untouched.
    var serverRaw: Data?

    var isFinished: Bool { result != nil }
    var moveCount: Int { (moves.count + 1) / 2 }

    var playerWon: Bool? {
        guard let result, result != .draw else { return nil }
        return (result == .whiteWins) == (settings.playerColor == .white)
    }

    var resultText: String {
        guard let result else { return "In progress" }
        if result == .draw { return "Draw" }
        return playerWon == true ? "You won" : "Carvus won"
    }

    /// All positions from the start through the last move.
    func positions() -> [Position] {
        var p = Position(fen: startFEN) ?? .start
        var out = [p]
        for u in moves {
            guard let m = Move(uci: u) else { break }
            p = p.applying(m)
            out.append(p)
        }
        return out
    }

    /// Share of plies where White's chance stayed between 30% and 70%.
    var closeShare: Double? {
        let e = evals.compactMap { $0 }
        guard !e.isEmpty else { return nil }
        return Double(e.filter { (0.3...0.7).contains($0) }.count) / Double(e.count)
    }

    var pgn: String {
        var tags = [
            "[Event \"TinyChat vs Carvus\"]",
            "[Date \"\(Self.pgnDate.string(from: createdAt))\"]",
            "[White \"\(settings.playerColor == .white ? "You" : "Carvus")\"]",
            "[Black \"\(settings.playerColor == .black ? "You" : "Carvus")\"]",
            "[Result \"\(result.map { $0 == .draw ? "1/2-1/2" : $0.score } ?? "*")\"]",
        ]
        if startFEN != Position.startFEN { tags.append("[FEN \"\(startFEN)\"]") }
        var body = ""
        let startBlack = (Position(fen: startFEN)?.turn ?? .white) == .black
        let firstNo = Position(fen: startFEN)?.fullmove ?? 1
        for (i, san) in sans.enumerated() {
            let ply = i + (startBlack ? 1 : 0)
            if ply % 2 == 0 { body += "\(firstNo + ply / 2). " } else if i == 0 { body += "\(firstNo)... " }
            body += san + " "
        }
        body += result.map { $0 == .draw ? "1/2-1/2" : $0.score } ?? "*"
        return tags.joined(separator: "\n") + "\n\n" + body
    }

    private static let pgnDate: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy.MM.dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()
}

enum ChessRules {
    /// Whether the game is over after the last position, and why.
    static func outcome(positions: [Position]) -> (GameResult, EndReason)? {
        guard let p = positions.last else { return nil }
        if p.legalMoves().isEmpty {
            if p.inCheck { return (p.turn == .white ? .blackWins : .whiteWins, .checkmate) }
            return (.draw, .stalemate)
        }
        if p.insufficientMaterial { return (.draw, .insufficient) }
        if p.halfmove >= 100 { return (.draw, .fiftyMove) }
        let key = p.repetitionKey
        if positions.filter({ $0.repetitionKey == key }).count >= 3 { return (.draw, .repetition) }
        return nil
    }

    /// How many times this position has already appeared.
    static func repeats(of p: Position, in positions: [Position]) -> Int {
        let key = p.repetitionKey
        return positions.filter { $0.repetitionKey == key }.count
    }
}
