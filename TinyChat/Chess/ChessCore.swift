import Foundation

// Plain chess rules: board, FEN, legal moves, SAN. No dependencies, so CI can perft-test it with swiftc.
// Squares are 0...63 with a1 = 0, b1 = 1, ..., h8 = 63.

enum PieceColor: Int, Codable, Hashable, Sendable {
    case white = 0, black = 1
    var opposite: PieceColor { self == .white ? .black : .white }
}

enum PieceKind: Int, Codable, Hashable, CaseIterable, Sendable {
    case pawn = 0, knight, bishop, rook, queen, king

    var letter: Character {
        switch self {
        case .pawn: return "p"
        case .knight: return "n"
        case .bishop: return "b"
        case .rook: return "r"
        case .queen: return "q"
        case .king: return "k"
        }
    }

    /// Rough material value in pawns (king = 0).
    var value: Int {
        switch self {
        case .pawn: return 1
        case .knight, .bishop: return 3
        case .rook: return 5
        case .queen: return 9
        case .king: return 0
        }
    }

    init?(letter: Character) {
        switch letter.lowercased() {
        case "p": self = .pawn
        case "n": self = .knight
        case "b": self = .bishop
        case "r": self = .rook
        case "q": self = .queen
        case "k": self = .king
        default: return nil
        }
    }
}

struct Piece: Hashable, Codable, Sendable {
    var kind: PieceKind
    var color: PieceColor

    var fenChar: Character {
        color == .white ? Character(kind.letter.uppercased()) : kind.letter
    }
}

enum Sq {
    static func file(_ s: Int) -> Int { s & 7 }
    static func rank(_ s: Int) -> Int { s >> 3 }
    static func make(_ file: Int, _ rank: Int) -> Int { rank * 8 + file }
    static func name(_ s: Int) -> String {
        let f = Character(UnicodeScalar(UInt8(97 + file(s))))
        return "\(f)\(rank(s) + 1)"
    }
    static func parse(_ text: Substring) -> Int? {
        guard text.count == 2, let f = text.first?.asciiValue, let r = text.last?.wholeNumberValue,
              (97...104).contains(f), (1...8).contains(r) else { return nil }
        return make(Int(f) - 97, r - 1)
    }
}

struct Move: Hashable, Codable, Sendable {
    var from: Int
    var to: Int
    var promotion: PieceKind?

    /// "e2e4", "e7e8q"
    var uci: String { Sq.name(from) + Sq.name(to) + (promotion.map { String($0.letter) } ?? "") }

    init(from: Int, to: Int, promotion: PieceKind? = nil) {
        self.from = from; self.to = to; self.promotion = promotion
    }

    init?(uci: String) {
        let s = Substring(uci)
        guard s.count == 4 || s.count == 5,
              let f = Sq.parse(s.prefix(2)), let t = Sq.parse(s.dropFirst(2).prefix(2)) else { return nil }
        from = f; to = t
        promotion = s.count == 5 ? PieceKind(letter: s.last!) : nil
    }
}

struct CastlingRights: Hashable, Codable, Sendable {
    var whiteKing = true, whiteQueen = true, blackKing = true, blackQueen = true
    static let none = CastlingRights(whiteKing: false, whiteQueen: false, blackKing: false, blackQueen: false)
}

struct Position: Hashable, Codable, Sendable {
    var board: [Piece?] = Array(repeating: nil, count: 64)
    var turn: PieceColor = .white
    var castling = CastlingRights()
    var epSquare: Int?
    var halfmove = 0
    var fullmove = 1

    static let startFEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
    static var start: Position { Position(fen: startFEN)! }

    subscript(_ s: Int) -> Piece? {
        get { board[s] }
        set { board[s] = newValue }
    }

    // MARK: FEN

    init() {}

    init?(fen: String) {
        let parts = fen.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 4 else { return nil }
        var rank = 7, file = 0
        for ch in parts[0] {
            if ch == "/" { rank -= 1; file = 0; continue }
            if let n = ch.wholeNumberValue { file += n; continue }
            guard let kind = PieceKind(letter: ch), rank >= 0, file < 8 else { return nil }
            board[Sq.make(file, rank)] = Piece(kind: kind, color: ch.isUppercase ? .white : .black)
            file += 1
        }
        turn = parts[1] == "b" ? .black : .white
        let c = parts[2]
        castling = CastlingRights(whiteKing: c.contains("K"), whiteQueen: c.contains("Q"),
                                  blackKing: c.contains("k"), blackQueen: c.contains("q"))
        epSquare = parts[3] == "-" ? nil : Sq.parse(parts[3])
        halfmove = parts.count > 4 ? Int(parts[4]) ?? 0 : 0
        fullmove = parts.count > 5 ? Int(parts[5]) ?? 1 : 1
    }

    var fen: String { placementFEN + " " + (turn == .white ? "w" : "b") + " " + castlingFEN + " " + (epSquare.map(Sq.name) ?? "-") + " \(halfmove) \(fullmove)" }

    var placementFEN: String {
        var out = ""
        for rank in stride(from: 7, through: 0, by: -1) {
            var empty = 0
            for file in 0..<8 {
                if let p = board[Sq.make(file, rank)] {
                    if empty > 0 { out += "\(empty)"; empty = 0 }
                    out.append(p.fenChar)
                } else { empty += 1 }
            }
            if empty > 0 { out += "\(empty)" }
            if rank > 0 { out += "/" }
        }
        return out
    }

    var castlingFEN: String {
        var s = ""
        if castling.whiteKing { s += "K" }
        if castling.whiteQueen { s += "Q" }
        if castling.blackKing { s += "k" }
        if castling.blackQueen { s += "q" }
        return s.isEmpty ? "-" : s
    }

    /// Identity for repetition: placement, side, castling, and en passant only if a capture is actually possible.
    var repetitionKey: String {
        let ep = epSquare.flatMap { ep in legalMoves().contains { $0.to == ep && self[$0.from]?.kind == .pawn } ? Sq.name(ep) : nil } ?? "-"
        return placementFEN + (turn == .white ? "w" : "b") + castlingFEN + ep
    }

    // MARK: Attacks

    static let knightSteps = [(1, 2), (2, 1), (2, -1), (1, -2), (-1, -2), (-2, -1), (-2, 1), (-1, 2)]
    static let kingSteps = [(1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1), (0, -1), (1, -1)]
    static let rookDirs = [(1, 0), (-1, 0), (0, 1), (0, -1)]
    static let bishopDirs = [(1, 1), (1, -1), (-1, 1), (-1, -1)]

    @inline(__always) private static func offset(_ s: Int, _ df: Int, _ dr: Int) -> Int? {
        let f = Sq.file(s) + df, r = Sq.rank(s) + dr
        return (0..<8).contains(f) && (0..<8).contains(r) ? Sq.make(f, r) : nil
    }

    func isAttacked(_ s: Int, by color: PieceColor) -> Bool {
        // Pawns
        let dir = color == .white ? -1 : 1 // look back toward the attacker's side
        for df in [-1, 1] {
            if let a = Self.offset(s, df, dir), let p = board[a], p.color == color, p.kind == .pawn { return true }
        }
        for (df, dr) in Self.knightSteps {
            if let a = Self.offset(s, df, dr), let p = board[a], p.color == color, p.kind == .knight { return true }
        }
        for (df, dr) in Self.kingSteps {
            if let a = Self.offset(s, df, dr), let p = board[a], p.color == color, p.kind == .king { return true }
        }
        for (df, dr) in Self.rookDirs {
            var cur = s
            while let n = Self.offset(cur, df, dr) {
                if let p = board[n] {
                    if p.color == color && (p.kind == .rook || p.kind == .queen) { return true }
                    break
                }
                cur = n
            }
        }
        for (df, dr) in Self.bishopDirs {
            var cur = s
            while let n = Self.offset(cur, df, dr) {
                if let p = board[n] {
                    if p.color == color && (p.kind == .bishop || p.kind == .queen) { return true }
                    break
                }
                cur = n
            }
        }
        return false
    }

    func kingSquare(_ color: PieceColor) -> Int? {
        board.firstIndex { $0 == Piece(kind: .king, color: color) }
    }

    var inCheck: Bool {
        guard let k = kingSquare(turn) else { return false }
        return isAttacked(k, by: turn.opposite)
    }

    // MARK: Moves

    func pseudoMoves() -> [Move] {
        var moves: [Move] = []
        moves.reserveCapacity(48)
        let us = turn
        for s in 0..<64 {
            guard let p = board[s], p.color == us else { continue }
            switch p.kind {
            case .pawn:
                let fwd = us == .white ? 1 : -1
                let startRank = us == .white ? 1 : 6
                let lastRank = us == .white ? 7 : 0
                func add(_ to: Int) {
                    if Sq.rank(to) == lastRank {
                        for k in [PieceKind.queen, .rook, .bishop, .knight] { moves.append(Move(from: s, to: to, promotion: k)) }
                    } else {
                        moves.append(Move(from: s, to: to))
                    }
                }
                if let one = Self.offset(s, 0, fwd), board[one] == nil {
                    add(one)
                    if Sq.rank(s) == startRank, let two = Self.offset(s, 0, 2 * fwd), board[two] == nil {
                        moves.append(Move(from: s, to: two))
                    }
                }
                for df in [-1, 1] {
                    guard let t = Self.offset(s, df, fwd) else { continue }
                    if let q = board[t], q.color != us { add(t) } else if t == epSquare { moves.append(Move(from: s, to: t)) }
                }
            case .knight, .king:
                for (df, dr) in (p.kind == .knight ? Self.knightSteps : Self.kingSteps) {
                    guard let t = Self.offset(s, df, dr) else { continue }
                    if let q = board[t], q.color == us { continue }
                    moves.append(Move(from: s, to: t))
                }
                if p.kind == .king { addCastles(from: s, into: &moves) }
            case .bishop, .rook, .queen:
                let dirs = p.kind == .bishop ? Self.bishopDirs : p.kind == .rook ? Self.rookDirs : Self.rookDirs + Self.bishopDirs
                for (df, dr) in dirs {
                    var cur = s
                    while let t = Self.offset(cur, df, dr) {
                        if let q = board[t] {
                            if q.color != us { moves.append(Move(from: s, to: t)) }
                            break
                        }
                        moves.append(Move(from: s, to: t))
                        cur = t
                    }
                }
            }
        }
        return moves
    }

    private func addCastles(from s: Int, into moves: inout [Move]) {
        let us = turn, them = turn.opposite
        let home = us == .white ? 4 : 60
        guard s == home, !isAttacked(home, by: them) else { return }
        let rookPiece = Piece(kind: .rook, color: us)
        let kingSide = us == .white ? castling.whiteKing : castling.blackKing
        let queenSide = us == .white ? castling.whiteQueen : castling.blackQueen
        if kingSide, board[home + 1] == nil, board[home + 2] == nil, board[home + 3] == rookPiece,
           !isAttacked(home + 1, by: them), !isAttacked(home + 2, by: them) {
            moves.append(Move(from: home, to: home + 2))
        }
        if queenSide, board[home - 1] == nil, board[home - 2] == nil, board[home - 3] == nil, board[home - 4] == rookPiece,
           !isAttacked(home - 1, by: them), !isAttacked(home - 2, by: them) {
            moves.append(Move(from: home, to: home - 2))
        }
    }

    func legalMoves() -> [Move] {
        pseudoMoves().filter { m in
            let next = applying(m)
            guard let k = next.kingSquare(turn) else { return false }
            return !next.isAttacked(k, by: turn.opposite)
        }
    }

    func legalMoves(from s: Int) -> [Move] { legalMoves().filter { $0.from == s } }

    func isCapture(_ m: Move) -> Bool {
        board[m.to] != nil || (board[m.from]?.kind == .pawn && m.to == epSquare && Sq.file(m.from) != Sq.file(m.to))
    }

    /// Plays a move (assumed pseudo-legal) and returns the new position.
    func applying(_ m: Move) -> Position {
        var p = self
        guard let piece = p.board[m.from] else { return p }
        let us = piece.color
        let captured = p.board[m.to]
        var isEnPassant = false

        p.board[m.from] = nil
        if piece.kind == .pawn, m.to == epSquare, captured == nil, Sq.file(m.from) != Sq.file(m.to) {
            isEnPassant = true
            p.board[m.to + (us == .white ? -8 : 8)] = nil
        }
        p.board[m.to] = m.promotion.map { Piece(kind: $0, color: us) } ?? piece

        // Castling: move the rook too.
        if piece.kind == .king, abs(m.to - m.from) == 2 {
            if m.to > m.from { p.board[m.from + 1] = p.board[m.from + 3]; p.board[m.from + 3] = nil }
            else { p.board[m.from - 1] = p.board[m.from - 4]; p.board[m.from - 4] = nil }
        }

        // Castling rights.
        if piece.kind == .king {
            if us == .white { p.castling.whiteKing = false; p.castling.whiteQueen = false }
            else { p.castling.blackKing = false; p.castling.blackQueen = false }
        }
        for sq in [m.from, m.to] {
            switch sq {
            case 0: p.castling.whiteQueen = false
            case 7: p.castling.whiteKing = false
            case 56: p.castling.blackQueen = false
            case 63: p.castling.blackKing = false
            default: break
            }
        }

        p.epSquare = (piece.kind == .pawn && abs(m.to - m.from) == 16) ? (m.from + m.to) / 2 : nil
        p.halfmove = (piece.kind == .pawn || captured != nil || isEnPassant) ? 0 : halfmove + 1
        if us == .black { p.fullmove += 1 }
        p.turn = us.opposite
        return p
    }

    // MARK: SAN

    func san(_ m: Move) -> String {
        guard let piece = board[m.from] else { return m.uci }
        var s = ""
        if piece.kind == .king, abs(m.to - m.from) == 2 {
            s = m.to > m.from ? "O-O" : "O-O-O"
        } else {
            let capture = isCapture(m)
            if piece.kind == .pawn {
                if capture { s.append(Character(UnicodeScalar(UInt8(97 + Sq.file(m.from))))) }
            } else {
                s.append(Character(piece.kind.letter.uppercased()))
                let rivals = legalMoves().filter { $0.to == m.to && $0.from != m.from && board[$0.from]?.kind == piece.kind }
                if !rivals.isEmpty {
                    let sameFile = rivals.contains { Sq.file($0.from) == Sq.file(m.from) }
                    let sameRank = rivals.contains { Sq.rank($0.from) == Sq.rank(m.from) }
                    if !sameFile { s.append(Character(UnicodeScalar(UInt8(97 + Sq.file(m.from))))) }
                    else if !sameRank { s += "\(Sq.rank(m.from) + 1)" }
                    else { s += Sq.name(m.from) }
                }
            }
            if capture { s += "x" }
            s += Sq.name(m.to)
            if let promo = m.promotion { s += "=" + String(promo.letter).uppercased() }
        }
        let next = applying(m)
        if next.inCheck { s += next.legalMoves().isEmpty ? "#" : "+" }
        return s
    }

    /// Parses SAN like "Nf3", "exd5", "O-O", "e8=Q+".
    func move(fromSAN raw: String) -> Move? {
        let clean = raw.replacingOccurrences(of: "+", with: "").replacingOccurrences(of: "#", with: "")
            .replacingOccurrences(of: "!", with: "").replacingOccurrences(of: "?", with: "")
        return legalMoves().first { san($0).replacingOccurrences(of: "+", with: "").replacingOccurrences(of: "#", with: "") == clean }
    }

    // MARK: Material

    func material(_ color: PieceColor) -> Int {
        board.compactMap { $0 }.filter { $0.color == color }.map(\.kind.value).reduce(0, +)
    }

    var insufficientMaterial: Bool {
        let pieces = board.enumerated().compactMap { i, p in p.map { (i, $0) } }.filter { $0.1.kind != .king }
        if pieces.isEmpty { return true }
        if pieces.contains(where: { [.pawn, .rook, .queen].contains($0.1.kind) }) { return false }
        if pieces.count == 1 { return true } // lone minor piece
        // Only bishops, all on the same colour of square.
        if pieces.allSatisfy({ $0.1.kind == .bishop }) {
            let colors = Set(pieces.map { (Sq.file($0.0) + Sq.rank($0.0)) % 2 })
            return colors.count == 1
        }
        return false
    }

    // MARK: Perft (move-generation self-test)

    func perft(_ depth: Int) -> Int {
        if depth == 0 { return 1 }
        let moves = legalMoves()
        if depth == 1 { return moves.count }
        return moves.reduce(0) { $0 + applying($1).perft(depth - 1) }
    }
}
