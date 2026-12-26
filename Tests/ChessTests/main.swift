// Chess rules self-test: perft counts from the Chess Programming Wiki, plus SAN, FEN and game-end checks.
import Foundation

var failures = 0
func expect(_ cond: Bool, _ what: String) {
    if cond { print("ok   \(what)") } else { print("FAIL \(what)"); failures += 1 }
}

let perfts: [(String, String, [Int])] = [
    ("start", Position.startFEN, [20, 400, 8902, 197281]),
    ("kiwipete", "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1", [48, 2039, 97862]),
    ("pos3", "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1", [14, 191, 2812, 43238]),
    ("pos4", "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1", [6, 264, 9467]),
    ("pos5", "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8", [44, 1486, 62379]),
    ("pos6", "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10", [46, 2079, 89890]),
]
for (name, fen, counts) in perfts {
    guard let p = Position(fen: fen) else { expect(false, "parse \(name)"); continue }
    for (i, want) in counts.enumerated() {
        let got = p.perft(i + 1)
        expect(got == want, "perft \(name) depth \(i + 1): \(got) (want \(want))")
    }
}

// FEN round trip
for (_, fen, _) in perfts { expect(Position(fen: fen)!.fen == fen, "FEN round trip \(fen.prefix(20))") }

// SAN
let start = Position.start
expect(start.san(Move(uci: "g1f3")!) == "Nf3", "SAN Nf3")
expect(start.san(Move(uci: "e2e4")!) == "e4", "SAN e4")
let kiwi = Position(fen: perfts[1].1)!
expect(kiwi.san(Move(uci: "e1g1")!) == "O-O", "SAN O-O")
expect(kiwi.san(Move(uci: "e1c1")!) == "O-O-O", "SAN O-O-O")
expect(kiwi.san(Move(uci: "e5f7")!) == "Nxf7", "SAN Nxf7")
let rooks = Position(fen: "4k3/8/8/8/8/8/4K3/R6R w - - 0 1")!
expect(rooks.san(Move(uci: "a1d1")!) == "Rad1", "SAN file disambiguation Rad1")
let promo = Position(fen: "8/P7/8/8/8/8/8/k6K w - - 0 1")!
expect(promo.san(Move(uci: "a7a8q")!) == "a8=Q+", "SAN promotion with check a8=Q+")
let mate = Position(fen: "6k1/5ppp/8/8/8/8/8/R5K1 w - - 0 1")!
expect(mate.san(Move(uci: "a1a8")!) == "Ra8#", "SAN mate Ra8#")
expect(start.move(fromSAN: "Nc3")?.uci == "b1c3", "parse SAN Nc3")
expect(Position(fen: "rnbqkbnr/ppp1p1pp/8/3pPp2/8/8/PPPP1PPP/RNBQKBNR w KQkq f6 0 3")!.san(Move(uci: "e5f6")!) == "exf6", "SAN en passant")

// Game end
let fool = ["f2f3", "e7e5", "g2g4", "d8h4"]
var pos = [Position.start]
for u in fool { pos.append(pos.last!.applying(Move(uci: u)!)) }
expect(ChessRules.outcome(positions: pos)?.1 == .checkmate && ChessRules.outcome(positions: pos)?.0 == .blackWins, "fool's mate")
let stale = Position(fen: "7k/5Q2/6K1/8/8/8/8/8 b - - 0 1")!
expect(ChessRules.outcome(positions: [stale])?.1 == .stalemate, "stalemate")
expect(Position(fen: "8/8/4k3/8/8/2B5/4K3/8 w - - 0 1")!.insufficientMaterial, "K+B vs K insufficient")
expect(!Position(fen: "8/8/4k3/8/8/2R5/4K3/8 w - - 0 1")!.insufficientMaterial, "K+R vs K is enough")
var rep = [Position.start]
for u in ["g1f3", "g8f6", "f3g1", "f6g8", "g1f3", "g8f6", "f3g1", "f6g8"] { rep.append(rep.last!.applying(Move(uci: u)!)) }
expect(ChessRules.outcome(positions: rep)?.1 == .repetition, "threefold repetition")

// Carvus codec against the spec's test vectors (planes, legal move count, every move index)
struct Vectors: Decodable {
    struct P: Decodable {
        var fen: String
        var planes_nonzero: [[Double]]
        var plane17_halfmove: Double
        var legal_moves: Int
        var move_indices: [String: Int]
    }
    var positions: [P]
}
let vecPath = CommandLine.arguments.dropFirst().first ?? "Tests/ChessTests/test_vectors.json"
if let data = FileManager.default.contents(atPath: vecPath), let vectors = try? JSONDecoder().decode(Vectors.self, from: data) {
    for v in vectors.positions {
        guard let p = Position(fen: v.fen) else { expect(false, "parse \(v.fen)"); continue }
        let legal = p.legalMoves()
        var planes = [Float](repeating: -1, count: CarvusCodec.floatsPerPosition)
        CarvusCodec.encode(p, legal: legal, into: &planes, at: 0)
        var want = [Float](repeating: 0, count: CarvusCodec.floatsPerPosition)
        for e in v.planes_nonzero { want[Int(e[0]) * 64 + Int(e[1]) * 8 + Int(e[2])] = Float(e[3]) }
        for s in 0..<64 { want[17 * 64 + s] = Float(v.plane17_halfmove); want[18 * 64 + s] = 1 }
        let bad = (0..<want.count).filter { abs(want[$0] - planes[$0]) > 1e-6 }
        expect(bad.isEmpty, "planes \(v.fen.prefix(28)) (\(bad.count) differ\(bad.first.map { ", first plane \($0 / 64) sq \($0 % 64)" } ?? ""))")
        expect(legal.count == v.legal_moves, "legal moves \(v.fen.prefix(28)): \(legal.count) (want \(v.legal_moves))")
        let wrong = legal.filter { v.move_indices[$0.uci] != CarvusCodec.index($0, turn: p.turn) }.map(\.uci)
        expect(wrong.isEmpty && v.move_indices.count == legal.count, "move indices \(v.fen.prefix(28)) \(wrong.prefix(3))")
    }
} else {
    expect(false, "read test vectors at \(vecPath)")
}

// Brain with the built-in evaluator (the network itself is checked on the phone by its self-test)
let brain = CarvusBrain(evaluator: ClassicEvaluator())
do {
    let pick = try brain.pickMove(history: [Position.start], settings: CarvusGameSettings(), random: { 0.5 })
    expect(Position.start.legalMoves().contains(pick.move), "Carvus picks a legal opening move (\(Position.start.san(pick.move)), \(pick.why))")
    let backRank = Position(fen: "6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1")!
    var win = CarvusGameSettings(); win.playToWinFrom = 1
    let mating = try brain.pickMove(history: [backRank], settings: win)
    expect(mating.move.uci == "d1d8", "play-to-win finds the back-rank mate (\(mating.move.uci))")
    let line = try brain.evaluateFully(history: [backRank])
    expect(line?.final == true && line?.bestMove?.uci == "d1d8" && line?.whiteWin == 1, "analysis: mate scores 1.0 with d1d8 (\(line?.bestSAN ?? "-"), \(line?.whiteWin ?? -1))")
    var depths: [Int] = []
    try brain.analyse(history: [Position.start], cancelled: { false }) { depths.append($0.depth) }
    expect(depths == [0, 1, 2, 3], "analysis reports every depth (\(depths))")
    let staleLine = try brain.evaluateFully(history: [stale])
    expect(staleLine?.whiteWin == 0.5 && staleLine?.depth == 0, "stalemate scores exactly 0.5")
} catch { expect(false, "brain threw \(error)") }

// Ratings, accuracy, Elo (spec sections 7 and 8)
let m = Move(uci: "e2e4")!, other = Move(uci: "d2d4")!
expect(CarvusRatings.rate(ply: 0, whiteBefore: 0.55, whiteAfter: 0.55, whitePrev: nil, played: m, best: other, legalCount: 20, moverIsWhite: true).rating == .best, "no loss = best")
expect(CarvusRatings.rate(ply: 0, whiteBefore: 0.55, whiteAfter: 0.53, whitePrev: nil, played: m, best: other, legalCount: 20, moverIsWhite: true).rating == .excellent, "0.02 = excellent")
expect(CarvusRatings.rate(ply: 0, whiteBefore: 0.55, whiteAfter: 0.47, whitePrev: nil, played: m, best: other, legalCount: 20, moverIsWhite: true).rating == .inaccuracy, "0.08 = inaccuracy")
expect(CarvusRatings.rate(ply: 1, whiteBefore: 0.40, whiteAfter: 0.65, whitePrev: nil, played: m, best: other, legalCount: 20, moverIsWhite: false).rating == .blunder, "Black losing 0.25 = blunder")
expect(CarvusRatings.rate(ply: 0, whiteBefore: 0.8, whiteAfter: 0.6, whitePrev: 0.5, played: m, best: other, legalCount: 20, moverIsWhite: true).rating == .miss, "missed gift = miss")
expect(CarvusRatings.rate(ply: 0, whiteBefore: 0.8, whiteAfter: 0.2, whitePrev: nil, played: m, best: other, legalCount: 1, moverIsWhite: true).rating == .only, "one legal move = forced")
expect(abs(CarvusRatings.moveAccuracy(before: 60, after: 60) - 100) < 0.01, "zero loss = 100% accuracy")
expect(CarvusRatings.elo(accuracy: 80) == 1700 && CarvusRatings.elo(accuracy: 75) == 1525 && CarvusRatings.elo(accuracy: 100) == 2900, "Elo table")
let est = CarvusRatings.estimate([(80, 20), (90, 20), (50, 5)])
expect(est?.elo == 1975 && est?.games == 2 && est?.plusMinus == 247, "running estimate (\(String(describing: est)))")
let acc = CarvusRatings.accuracy(whiteEvals: [0.5, 0.5, 0.5, 0.3], forWhite: true)
expect(acc?.1 == 2 && abs((acc?.0 ?? 0) - 70.0) < 0.5, "accuracy counts White's plies only (\(acc?.0 ?? -1))")

print(failures == 0 ? "\nAll chess tests passed." : "\n\(failures) chess test(s) failed.")
exit(failures == 0 ? 0 : 1)
