import Foundation

// Carvus model format 1 (CARVUS_SPEC.md sections 2 and 3). Pure Swift so CI can check it against test_vectors.json.
enum CarvusCodec {
    static let planes = 19
    static let policySize = 4168
    static let floatsPerPosition = planes * 64

    /// Whether an en-passant capture is actually legal (the spec sets plane 16 only then).
    static func epLegal(_ p: Position, legal: [Move]) -> Bool {
        guard let ep = p.epSquare else { return false }
        return legal.contains { $0.to == ep && p[$0.from]?.kind == .pawn && Sq.file($0.from) != Sq.file($0.to) }
    }

    /// Writes the 19x8x8 planes for `p` into `out` starting at `offset`. Seen from the side to move.
    static func encode(_ p: Position, legal: [Move], into out: inout [Float], at offset: Int) {
        for i in 0..<floatsPerPosition { out[offset + i] = 0 }
        let black = p.turn == .black
        for s in 0..<64 {
            guard let piece = p.board[s] else { continue }
            let mine = piece.color == p.turn
            let sq = black ? s ^ 56 : s
            out[offset + (piece.kind.rawValue + (mine ? 0 : 6)) * 64 + sq] = 1
        }
        let c = p.castling
        let rights = black ? [c.blackKing, c.blackQueen, c.whiteKing, c.whiteQueen]
                           : [c.whiteKing, c.whiteQueen, c.blackKing, c.blackQueen]
        for (i, on) in rights.enumerated() where on {
            for s in 0..<64 { out[offset + (12 + i) * 64 + s] = 1 }
        }
        if let ep = p.epSquare, epLegal(p, legal: legal) {
            out[offset + 16 * 64 + 40 + Sq.file(ep)] = 1
        }
        let hm = Float(min(255, p.halfmove)) / 100
        for s in 0..<64 {
            out[offset + 17 * 64 + s] = hm
            out[offset + 18 * 64 + s] = 1
        }
    }

    /// Policy index of a move, in the mover's frame.
    static func index(_ m: Move, turn: PieceColor) -> Int {
        var f = m.from, t = m.to
        if turn == .black { f ^= 56; t ^= 56 }
        if let promo = m.promotion, promo != .queen {
            let piece = promo == .knight ? 0 : promo == .bishop ? 1 : 2
            let ff = f % 8, tf = t % 8
            return 4096 + piece * 24 + ff * 3 + (tf - ff + 1)
        }
        return f * 64 + t
    }

    /// Softmax over the legal moves' logits only, so illegal moves never get any chance.
    static func legalProbs(_ legal: [Move], turn: PieceColor, logits: UnsafeBufferPointer<Float>) -> [Move: Double] {
        guard !legal.isEmpty else { return [:] }
        let ls = legal.map { Double(logits[index($0, turn: turn)]) }
        let mx = ls.max()!
        let ex = ls.map { exp($0 - mx) }
        let sum = ex.reduce(0, +)
        var out: [Move: Double] = [:]
        for (i, m) in legal.enumerated() { out[m] = ex[i] / sum }
        return out
    }

    static func sigmoid(_ x: Double) -> Double { 1 / (1 + exp(-x)) }
}
