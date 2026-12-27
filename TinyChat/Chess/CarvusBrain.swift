import Foundation

// The thinking side of Carvus: what the network says about a position, how Carvus picks a move,
// the eval-bar analysis, move ratings and the Elo estimate. The network itself is behind
// `PositionEvaluator`, so the trained ONNX model drops in without touching any of this.

/// What a network says about one position.
struct NetOutput: Sendable {
    /// Probability for each legal move (sums to ~1). The "how natural is this move" signal.
    var moveProbs: [Move: Double]
    /// Winning chance for the side to move, 0...1.
    var win: Double
}

protocol PositionEvaluator: Sendable {
    var name: String { get }
    func evaluate(_ positions: [Position]) throws -> [NetOutput]
}

// MARK: - Built-in fallback (used until a Carvus model file is installed)

/// Small hand-written evaluator: material, piece placement and mobility, with a heuristic move prior.
/// It keeps the board, analysis and ratings fully working before a trained model is on the phone.
struct ClassicEvaluator: PositionEvaluator {
    var name: String { "Built-in (no model)" }

    func evaluate(_ positions: [Position]) throws -> [NetOutput] {
        positions.map(evaluate)
    }

    func evaluate(_ p: Position) -> NetOutput {
        let moves = p.legalMoves()
        if moves.isEmpty { return NetOutput(moveProbs: [:], win: p.inCheck ? 0 : 0.5) }
        let cp = Double(score(p))
        let win = 1 / (1 + exp(-cp / 250))
        var logits: [Move: Double] = [:]
        for m in moves { logits[m] = prior(p, m) }
        let mx = logits.values.max() ?? 0
        let ex = logits.mapValues { exp($0 - mx) }
        let sum = ex.values.reduce(0, +)
        return NetOutput(moveProbs: ex.mapValues { $0 / sum }, win: win)
    }

    /// Centipawns for the side to move.
    func score(_ p: Position) -> Int {
        var s = 0
        for i in 0..<64 {
            guard let piece = p.board[i] else { continue }
            let v = [100, 320, 330, 500, 900, 0][piece.kind.rawValue] + placement(piece, i)
            s += piece.color == p.turn ? v : -v
        }
        return s
    }

    private func placement(_ piece: Piece, _ sq: Int) -> Int {
        let f = Sq.file(sq), r = piece.color == .white ? Sq.rank(sq) : 7 - Sq.rank(sq)
        let center = 3.5 - (abs(Double(f) - 3.5) + abs(Double(r) - 3.5)) / 2
        switch piece.kind {
        case .pawn: return r * 6 + (f >= 2 && f <= 5 ? r * 3 : 0)
        case .knight: return Int(center * 10)
        case .bishop: return Int(center * 6)
        case .rook: return r == 6 ? 20 : 0
        case .queen: return Int(center * 3)
        case .king: return r == 0 ? (f <= 2 || f >= 6 ? 20 : 0) : -r * 8
        }
    }

    private func prior(_ p: Position, _ m: Move) -> Double {
        guard let piece = p[m.from] else { return 0 }
        var x = 0.0
        if let victim = p[m.to] { x += Double(victim.kind.value) * 0.9 - Double(piece.kind.value) * 0.15 + 0.6 }
        if m.promotion == .queen { x += 3 }
        if m.promotion != nil && m.promotion != .queen { x -= 2 }
        let next = p.applying(m)
        if next.inCheck { x += 0.6 }
        // Hanging the moved piece is unnatural.
        if next.isAttacked(m.to, by: p.turn.opposite) && !next.isAttacked(m.to, by: p.turn) && piece.kind != .pawn {
            x -= Double(piece.kind.value) * 0.5
        }
        // Development and centre.
        let homeRank = p.turn == .white ? 0 : 7
        if (piece.kind == .knight || piece.kind == .bishop) && Sq.rank(m.from) == homeRank { x += 0.7 }
        let cf = abs(Double(Sq.file(m.to)) - 3.5), cr = abs(Double(Sq.rank(m.to)) - 3.5)
        x += (3.5 - (cf + cr) / 2) * 0.12
        if piece.kind == .king && abs(m.to - m.from) == 2 { x += 1.2 }
        if piece.kind == .king && abs(m.to - m.from) != 2 && p.fullmove < 30 { x -= 0.8 }
        if piece.kind == .queen && p.fullmove < 8 { x -= 0.5 }
        return x
    }
}

// MARK: - Brain (a port of carvus.js, CARVUS_SPEC.md format 1)

/// Exact score for the side to move when the game is over or a draw can be claimed.
/// With `history` (positions up to and including `p`) threefold repetition counts too.
func carvusTerminal(_ p: Position, legal: [Move], history: [Position]? = nil) -> Double? {
    if legal.isEmpty { return p.inCheck ? 0 : 0.5 }
    if p.insufficientMaterial || p.halfmove >= 100 { return 0.5 }
    if let history, ChessRules.repeats(of: p, in: history) >= 3 { return 0.5 }
    return nil
}

/// Carvus's style knobs (spec section 5).
struct CarvusStyle: Sendable {
    var target = 0.58
    var band = 0.07
    var width = 8
    var replyWidth = 6
    var minProb = 0.01
    var relProb = 0.03
    var temperature = 0.7
    var winFromMove = 0
    var probWeight = 0.03

    init(settings: CarvusGameSettings) {
        target = settings.target
        winFromMove = settings.playToWinFrom ?? 0
        temperature = settings.temperature
    }
    init() {}
}

struct CarvusThought: Sendable, Hashable {
    var move: Move
    var san: String
    var prob: Double
    var score: Double  // Carvus's expected score after this move and the likely replies
}

struct CarvusPick: Sendable {
    var move: Move
    var why: String
    var target: Double
    var candidates: [CarvusThought]
}

struct AnalysisLine: Sendable, Equatable {
    var depth: Int
    /// Expected score for White, 0...1.
    var whiteWin: Double
    var bestMove: Move?
    var bestSAN: String?
    var final: Bool
}

final class CarvusBrain: @unchecked Sendable {
    let evaluator: PositionEvaluator
    init(evaluator: PositionEvaluator) { self.evaluator = evaluator }

    /// Phone widths for the eval bar, ratings and Elo (spec section 6).
    static let phoneWidths = [10, 6, 4]

    // MARK: Picking a move

    /// Carvus's move. `history` runs from the game's start to the current position, so repetitions count.
    func pickMove(history: [Position], settings: CarvusGameSettings, random: () -> Double = { Double.random(in: 0..<1) }) throws -> CarvusPick {
        let st = CarvusStyle(settings: settings)
        let first = try chooseOnce(history, st, random)
        guard first.why == "easing off" else { return first }
        var wide = st
        wide.width = 16; wide.minProb = 0.003; wide.relProb = 0; wide.probWeight = 0.05
        var again = try chooseOnce(history, wide, random)
        again.why = again.why == "easing off" ? "easing off, looked wider" : again.why + " (looked wider)"
        return again
    }

    private func chooseOnce(_ history: [Position], _ st: CarvusStyle, _ random: () -> Double) throws -> CarvusPick {
        guard let p = history.last else { throw CancellationError() }
        let target = st.winFromMove > 0 && p.fullmove >= st.winFromMove ? 1.0 : st.target
        let rootLegal = p.legalMoves()
        guard !rootLegal.isEmpty else { throw CancellationError() }
        let root = try evaluator.evaluate([p])[0]
        let cands = Self.addMates(p, rootLegal, Self.plausible(root.moveProbs, st.minProb, st.relProb, st.width))

        // Ply 1
        struct Node { var pos: Position; var legal: [Move]; var exact: Double? }
        let ply1: [Node] = cands.map { c in
            let pos = p.applying(c.0)
            let legal = pos.legalMoves()
            return Node(pos: pos, legal: legal, exact: carvusTerminal(pos, legal: legal, history: history + [pos]))
        }
        let live = ply1.indices.filter { ply1[$0].exact == nil }
        let e1 = try evaluator.evaluate(live.map { ply1[$0].pos })

        // Ply 2: the opponent's plausible replies
        var reps: [(owner: Int, node: Node)] = []
        for (j, i) in live.enumerated() {
            for r in Self.plausible(e1[j].moveProbs, st.minProb, st.relProb, st.replyWidth) {
                let pos = ply1[i].pos.applying(r.0)
                let legal = pos.legalMoves()
                reps.append((i, Node(pos: pos, legal: legal, exact: carvusTerminal(pos, legal: legal, history: history + [ply1[i].pos, pos]))))
            }
        }
        let need = reps.indices.filter { reps[$0].node.exact == nil }
        let e2 = try evaluator.evaluate(need.map { reps[$0].node.pos })
        var repScore = [Double](repeating: 0, count: reps.count)
        for (k, r) in need.enumerated() { repScore[r] = e2[k].win }
        for (k, r) in reps.enumerated() where r.node.exact != nil { repScore[k] = r.node.exact! }

        var scores: [Double] = []
        for i in cands.indices {
            if let x = ply1[i].exact { scores.append(1 - x); continue }
            let s1 = 1 - e1[live.firstIndex(of: i)!].win
            let mine = reps.indices.filter { reps[$0].owner == i }.map { repScore[$0] }
            let s = mine.min() ?? s1
            scores.append(0.7 * s + 0.3 * s1)   // soften: replies are only plausible guesses
        }
        return Self.pickFrom(p, cands, scores, target, st, random)
    }

    private static func pickFrom(_ p: Position, _ cands: [(Move, Double)], _ scores: [Double], _ target: Double,
                                 _ st: CarvusStyle, _ random: () -> Double) -> CarvusPick {
        let probs = cands.map(\.1)
        var pick = 0
        let why: String
        if target >= 0.99 {
            for i in scores.indices where scores[i] + 0.02 * probs[i] > scores[pick] + 0.02 * probs[pick] { pick = i }
            why = "playing to win"
        } else {
            let fine = scores.indices.filter { abs(scores[$0] - target) <= st.band }
            if !fine.isEmpty {
                if st.temperature > 0 {
                    let w = fine.map { pow(probs[$0] + 1e-6, 1 / st.temperature) }
                    var r = random() * w.reduce(0, +)
                    pick = fine[fine.count - 1]
                    for k in fine.indices { r -= w[k]; if r <= 0 { pick = fine[k]; break } }
                } else {
                    pick = fine[0]
                    for i in fine where probs[i] > probs[pick] { pick = i }
                }
                why = "within the band"
            } else {
                let util = scores.indices.map { -abs(scores[$0] - target) + st.probWeight * log(probs[$0] + 1e-3) }
                for i in util.indices where util[i] > util[pick] { pick = i }
                why = (scores.max() ?? 0) < target ? "fighting back" : "easing off"
            }
        }
        let thoughts = cands.indices.map { CarvusThought(move: cands[$0].0, san: p.san(cands[$0].0), prob: probs[$0], score: scores[$0]) }
        return CarvusPick(move: cands[pick].0, why: why, target: target, candidates: thoughts)
    }

    /// Plausible moves from the move head: at most `width`, each at least max(minProb, relProb × best).
    static func plausible(_ probs: [Move: Double], _ minProb: Double, _ relProb: Double, _ width: Int, minKeep: Int = 1) -> [(Move, Double)] {
        // Ties broken by UCI so results don't depend on dictionary order.
        let order = probs.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.uci < $1.key.uci }
        guard let top = order.first else { return [] }
        let floor = max(minProb, relProb * top.value)
        var keep = Array(order.filter { $0.value >= floor }.prefix(width))
        if keep.count < minKeep { keep = Array(order.prefix(min(minKeep, width))) }
        if keep.isEmpty { keep = [top] }
        return keep.map { ($0.key, $0.value) }
    }

    /// Adds any move that mates at once (the move head can miss them).
    static func addMates(_ p: Position, _ legal: [Move], _ cands: [(Move, Double)]) -> [(Move, Double)] {
        var out = cands
        for m in legal where !out.contains(where: { $0.0 == m }) {
            let next = p.applying(m)
            if next.inCheck && next.legalMoves().isEmpty { out.append((m, 0)) }
        }
        return out
    }

    // MARK: Analysis (eval bar, best move, ratings)

    private final class ANode {
        let pos: Position
        let move: Move?
        let legal: [Move]
        let exact: Double?
        var value = 0.5
        var probs: [Move: Double] = [:]
        var kids: [ANode] = []
        init(pos: Position, move: Move?, history: [Position]?) {
            self.pos = pos; self.move = move
            legal = pos.legalMoves()
            exact = carvusTerminal(pos, legal: legal, history: history)
        }
        var backed: Double { kids.isEmpty ? value : kids.map { 1 - $0.backed }.max()! }
    }

    /// Deepening search over plausible moves. Calls `onDepth` after each depth; stops when `cancelled` says so.
    /// `history` runs from the game's start to the position being analysed.
    func analyse(history: [Position], widths: [Int] = CarvusBrain.phoneWidths, cancelled: () -> Bool,
                 onDepth: (AnalysisLine) -> Void) throws {
        guard let p = history.last else { return }
        let whiteToMove = p.turn == .white
        let root = ANode(pos: p, move: nil, history: history)
        if let x = root.exact {
            onDepth(AnalysisLine(depth: 0, whiteWin: whiteToMove ? x : 1 - x, final: true))
            return
        }
        var level = [root]
        var prevRaw = 0.5
        for depth in 0...widths.count {
            if cancelled() { throw CancellationError() }
            let live = level.filter { $0.exact == nil }
            let ev = try evaluator.evaluate(live.map(\.pos))
            for (j, n) in live.enumerated() { n.value = ev[j].win; n.probs = ev[j].moveProbs }
            for n in level { if let x = n.exact { n.value = x } }
            if cancelled() { throw CancellationError() }

            let rootV = root.backed
            var best: ANode?
            for c in root.kids where best == nil || 1 - c.backed > 1 - best!.backed { best = c }
            let raw = whiteToMove ? rootV : 1 - rootV
            var white = raw
            if depth >= 2 && raw > 0 && raw < 1 && prevRaw > 0 && prevRaw < 1 { white = 0.5 * (raw + prevRaw) }
            prevRaw = raw
            let final = depth == widths.count
            onDepth(AnalysisLine(depth: depth, whiteWin: (white * 1e4).rounded() / 1e4,
                                 bestMove: best?.move, bestSAN: best?.move.map { p.san($0) }, final: final))
            if final { return }

            var next: [ANode] = []
            for n in live {
                let picks = Self.addMates(n.pos, n.legal, Self.plausible(n.probs, 0.01, 0.03, widths[depth], minKeep: depth == 0 ? 4 : 1))
                // Repetitions count just below the root, as in the reference.
                n.kids = picks.map { c in
                    let child = n.pos.applying(c.0)
                    return ANode(pos: child, move: c.0, history: depth == 0 ? history + [child] : nil)
                }
                n.probs = [:]
                next += n.kids
            }
            level = next
        }
    }

    /// The final analysis line only (for ratings).
    func evaluateFully(history: [Position], cancelled: () -> Bool = { false }) throws -> AnalysisLine? {
        var last: AnalysisLine?
        try analyse(history: history, cancelled: cancelled) { last = $0 }
        return last
    }
}

// MARK: - Ratings, accuracy and Elo (spec sections 7 and 8, "elo_v" 1)

enum CarvusRatings {
    static let version = 1

    /// Rates one move from White-view scores before (best line), after, and one move earlier.
    static func rate(ply: Int, whiteBefore: Double, whiteAfter: Double, whitePrev: Double?, played: Move, best: Move?,
                     legalCount: Int, moverIsWhite: Bool) -> RatedMove {
        let pov: (Double) -> Double = { moverIsWhite ? $0 : 1 - $0 }
        let bestNow = pov(whiteBefore), after = pov(whiteAfter)
        let loss = max(0, bestNow - after)
        if legalCount == 1 { return RatedMove(rating: .only, loss: loss) }
        if played == best || loss < 0.01 { return RatedMove(rating: .best, loss: loss) }
        var rating: MoveRating
        switch loss {
        case ..<0.025: rating = .excellent
        case ..<0.05: rating = .good
        case ..<0.10: rating = .inaccuracy
        case ..<0.20: rating = .mistake
        default: rating = .blunder
        }
        if let whitePrev, [.inaccuracy, .mistake, .blunder].contains(rating) {
            let gift = bestNow - pov(whitePrev)
            if gift >= 0.15 && bestNow >= 0.6 && loss >= 0.08 && after < bestNow - 0.08 { rating = .miss }
        }
        return RatedMove(rating: rating, loss: loss)
    }

    /// Lichess per-move accuracy; win% values are 0...100 for the player who moved.
    static func moveAccuracy(before: Double, after: Double) -> Double {
        min(100, max(0, 103.1668 * exp(-0.04354 * max(0, before - after)) - 3.1669))
    }

    /// Game accuracy for one side: the mean over its moves, forced moves skipped.
    /// `whiteEvals[k]` = White's score after k plies (k = 0...moves); `forced[k]` = ply k had one legal move.
    static func accuracy(whiteEvals: [Double], forWhite: Bool, startWhite: Bool = true, forced: [Bool] = []) -> (Double, Int)? {
        var acc: [Double] = []
        for k in 0..<max(0, whiteEvals.count - 1) {
            let moverWhite = (k % 2 == 0) == startWhite
            guard moverWhite == forWhite else { continue }
            if k < forced.count && forced[k] { continue }
            let pov: (Double) -> Double = { (forWhite ? $0 : 1 - $0) * 100 }
            acc.append(moveAccuracy(before: pov(whiteEvals[k]), after: pov(whiteEvals[k + 1])))
        }
        return acc.isEmpty ? nil : (acc.reduce(0, +) / Double(acc.count), acc.count)
    }

    static let eloTable: [(Double, Double)] = [(0, 100), (40, 400), (50, 700), (60, 1000), (70, 1350),
                                               (80, 1700), (85, 1950), (90, 2250), (95, 2600), (100, 2900)]

    static func elo(accuracy: Double) -> Int {
        for i in 1..<eloTable.count {
            let (a0, e0) = eloTable[i - 1], (a1, e1) = eloTable[i]
            if accuracy <= a1 { return Int((e0 + (e1 - e0) * (accuracy - a0) / (a1 - a0)).rounded()) }
        }
        return Int(eloTable.last!.1)
    }

    /// Running estimate: the last 10 games with 10+ moves by the player, weighted by moves.
    /// Input is oldest first: (accuracy, moves). Returns (elo, ±, games).
    static func estimate(_ games: [(accuracy: Double, moves: Int)]) -> (elo: Int, plusMinus: Int, games: Int)? {
        let use = games.filter { $0.moves >= 10 }.suffix(10)
        guard !use.isEmpty else { return nil }
        let w = Double(use.reduce(0) { $0 + $1.moves })
        let e = use.reduce(0.0) { $0 + Double(elo(accuracy: $1.accuracy)) * Double($1.moves) } / w
        return (Int(e.rounded()), Int((350 / Double(use.count).squareRoot()).rounded()), use.count)
    }
}
