import SwiftUI

/// Board colours: warm wood, readable in light and dark mode.
enum BoardTheme {
    static let light = Color(red: 0.94, green: 0.86, blue: 0.74)
    static let dark = Color(red: 0.71, green: 0.53, blue: 0.38)
    static let highlight = Color(red: 0.96, green: 0.72, blue: 0.32)
    static let ink = Color(red: 0.16, green: 0.12, blue: 0.10)
}

/// One chess piece, from Carvus's own SVG set (same pieces as the website).
struct PieceGlyph: View {
    let piece: Piece
    let size: CGFloat

    private var assetName: String {
        let kinds: [PieceKind: String] = [.king: "K", .queen: "Q", .rook: "R", .bishop: "B", .knight: "N", .pawn: "P"]
        return "piece-" + (piece.color == .white ? "w" : "b") + kinds[piece.kind]!
    }

    var body: some View {
        Image(assetName)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size * 0.92, height: size * 0.92)
            .shadow(color: .black.opacity(0.22), radius: size * 0.025, y: size * 0.025)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// A piece with a stable identity, so moves slide instead of popping.
struct PieceSprite: Identifiable, Hashable {
    let id: Int
    var piece: Piece
    var square: Int

    /// Matches pieces between two boards: unchanged squares keep their sprite, moved pieces find the nearest
    /// old sprite of the same kind, everything else is new.
    static func diff(old: [PieceSprite], board: [Piece?], nextID: inout Int) -> [PieceSprite] {
        var result: [PieceSprite] = []
        var unused = old
        var pending: [(Int, Piece)] = []
        for sq in 0..<64 {
            guard let p = board[sq] else { continue }
            if let k = unused.firstIndex(where: { $0.square == sq && $0.piece == p }) {
                result.append(unused.remove(at: k))
            } else {
                pending.append((sq, p))
            }
        }
        for (sq, p) in pending {
            // Same piece first; otherwise a pawn of the same colour that just promoted.
            let match = unused.enumerated()
                .filter { $0.element.piece == p || ($0.element.piece.kind == .pawn && $0.element.piece.color == p.color && (Sq.rank(sq) == 0 || Sq.rank(sq) == 7)) }
                .min { dist($0.element.square, sq) < dist($1.element.square, sq) }
            if let match {
                var s = unused.remove(at: match.offset)
                s.square = sq; s.piece = p
                result.append(s)
            } else {
                result.append(PieceSprite(id: nextID, piece: p, square: sq))
                nextID += 1
            }
        }
        return result
    }

    private static func dist(_ a: Int, _ b: Int) -> Int {
        abs(Sq.file(a) - Sq.file(b)) + abs(Sq.rank(a) - Sq.rank(b))
    }
}

struct BoardView: View {
    let position: Position
    var lastMove: Move?
    /// Which side sits at the bottom.
    var whiteBottom = true
    /// Which side you can move (nil = look only).
    var movable: PieceColor?
    var onMove: (Int, Int) -> Void

    @State private var sprites: [PieceSprite] = []
    @State private var nextID = 0
    @State private var selected: Int?
    @State private var dragFrom: Int?
    @State private var dragOffset: CGSize = .zero
    @State private var legal: [Move] = []

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let sq = side / 8
            ZStack(alignment: .topLeading) {
                squares(sq)
                marks(sq)
                ForEach(sprites) { s in
                    let lifted = dragFrom == s.square
                    PieceGlyph(piece: s.piece, size: sq)
                        .scaleEffect(lifted ? 1.18 : 1)
                        .position(point(s.square, sq))
                        .offset(lifted ? dragOffset : .zero)
                        .zIndex(lifted ? 2 : 1)
                }
            }
            .frame(width: side, height: side)
            .contentShape(Rectangle())
            .gesture(drag(sq))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .aspectRatio(1, contentMode: .fit)
        .animation(.snappy(duration: 0.24), value: sprites)
        .onAppear { sync(animated: false) }
        .onChange(of: position) { _, _ in sync(animated: true) }
        .onChange(of: movable) { _, _ in legal = movable == position.turn ? position.legalMoves() : [] }
        .accessibilityElement()
        .accessibilityLabel("Chess board")
        .accessibilityValue(position.fen)
    }

    // MARK: Drawing

    private func squares(_ sq: CGFloat) -> some View {
        // Read state out here so every change redraws the canvas.
        let selected = selected, dragFrom = dragFrom, lastMove = lastMove, whiteBottom = whiteBottom
        return Canvas { ctx, _ in
            for s in 0..<64 {
                let p = point(s, sq)
                let rect = CGRect(x: p.x - sq / 2, y: p.y - sq / 2, width: sq, height: sq)
                let isLight = (Sq.file(s) + Sq.rank(s)) % 2 == 1
                ctx.fill(Path(rect), with: .color(isLight ? BoardTheme.light : BoardTheme.dark))
                if let m = lastMove, m.from == s || m.to == s {
                    ctx.fill(Path(rect), with: .color(BoardTheme.highlight.opacity(0.45)))
                }
                if selected == s || dragFrom == s {
                    ctx.fill(Path(rect), with: .color(Theme.ember.opacity(0.42)))
                }
                // Coordinates on the left and bottom edges.
                let fileEdge = whiteBottom ? Sq.rank(s) == 0 : Sq.rank(s) == 7
                let rankEdge = whiteBottom ? Sq.file(s) == 0 : Sq.file(s) == 7
                let ink = isLight ? BoardTheme.dark : BoardTheme.light
                if fileEdge {
                    let t = Text(String(Character(UnicodeScalar(UInt8(97 + Sq.file(s)))))).font(.system(size: sq * 0.2, weight: .semibold)).foregroundColor(ink)
                    ctx.draw(t, at: CGPoint(x: rect.maxX - sq * 0.12, y: rect.maxY - sq * 0.14))
                }
                if rankEdge {
                    let t = Text("\(Sq.rank(s) + 1)").font(.system(size: sq * 0.2, weight: .semibold)).foregroundColor(ink)
                    ctx.draw(t, at: CGPoint(x: rect.minX + sq * 0.12, y: rect.minY + sq * 0.15))
                }
            }
        }
    }

    private func marks(_ sq: CGFloat) -> some View {
        let from = dragFrom ?? selected
        let targets = from.map { f in Set(legal.filter { $0.from == f }.map(\.to)) } ?? []
        let checkSquare = position.inCheck ? position.kingSquare(position.turn) : nil
        return ZStack(alignment: .topLeading) {
            if let k = checkSquare {
                Circle()
                    .fill(RadialGradient(colors: [Color.red.opacity(0.75), Color.red.opacity(0)], center: .center, startRadius: 0, endRadius: sq * 0.6))
                    .frame(width: sq, height: sq)
                    .position(point(k, sq))
            }
            ForEach(Array(targets), id: \.self) { t in
                Group {
                    if position[t] != nil {
                        Circle().strokeBorder(BoardTheme.ink.opacity(0.28), lineWidth: sq * 0.08)
                    } else {
                        Circle().fill(BoardTheme.ink.opacity(0.24)).padding(sq * 0.34)
                    }
                }
                .frame(width: sq, height: sq)
                .position(point(t, sq))
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: Input

    private func drag(_ sq: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                guard movable != nil else { return }
                if dragFrom == nil, abs(v.translation.width) + abs(v.translation.height) > 6,
                   let s = square(at: v.startLocation, sq), position[s]?.color == movable {
                    dragFrom = s
                    selected = nil
                }
                if dragFrom != nil { dragOffset = v.translation }
            }
            .onEnded { v in
                guard movable != nil else { return }
                let target = square(at: v.location, sq)
                if let from = dragFrom {
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { dragFrom = nil; dragOffset = .zero }
                    if let target, legal.contains(where: { $0.from == from && $0.to == target }) {
                        drop(from, target)
                        onMove(from, target)
                    } else {
                        selected = from
                    }
                } else if let s = square(at: v.startLocation, sq) {
                    tap(s)
                }
            }
    }

    /// Leaves a dropped piece where the finger let go (no snap back), unless a promotion choice is still coming.
    private func drop(_ from: Int, _ to: Int) {
        guard !legal.contains(where: { $0.from == from && $0.to == to && $0.promotion != nil }) else { return }
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            sprites.removeAll { $0.square == to }
            if let i = sprites.firstIndex(where: { $0.square == from }) { sprites[i].square = to }
        }
    }

    private func tap(_ s: Int) {
        if let from = selected, legal.contains(where: { $0.from == from && $0.to == s }) {
            selected = nil
            onMove(from, s)
        } else if position[s]?.color == movable, selected != s {
            selected = s
        } else {
            selected = nil
        }
    }

    // MARK: Geometry

    private func point(_ s: Int, _ sq: CGFloat) -> CGPoint {
        let col = whiteBottom ? Sq.file(s) : 7 - Sq.file(s)
        let row = whiteBottom ? 7 - Sq.rank(s) : Sq.rank(s)
        return CGPoint(x: (CGFloat(col) + 0.5) * sq, y: (CGFloat(row) + 0.5) * sq)
    }

    private func square(at p: CGPoint, _ sq: CGFloat) -> Int? {
        let col = Int(floor(p.x / sq)), row = Int(floor(p.y / sq))
        guard (0..<8).contains(col), (0..<8).contains(row) else { return nil }
        return whiteBottom ? Sq.make(col, 7 - row) : Sq.make(7 - col, row)
    }

    private func sync(animated: Bool) {
        var id = nextID
        let next = PieceSprite.diff(old: animated ? sprites : [], board: position.board, nextID: &id)
        nextID = id
        if animated {
            sprites = next
        } else {
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { sprites = next }
        }
        selected = nil
        legal = movable == position.turn ? position.legalMoves() : []
    }
}
