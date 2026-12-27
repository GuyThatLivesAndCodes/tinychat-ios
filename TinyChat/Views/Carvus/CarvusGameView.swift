import SwiftUI

struct PendingPromotion: Identifiable {
    let from: Int, to: Int
    var id: Int { from * 64 + to }
}

/// Play (or review) one game against Carvus.
struct CarvusGameView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let gameID: UUID

    @State private var viewPly: Int?          // nil = following the live game
    @State private var flipped = false
    @State private var promotion: PendingPromotion?
    @State private var showNotes = false
    @State private var showSummary = false
    @State private var confirmResign = false
    @State private var confirmDelete = false

    private var store: CarvusStore { state.carvus }

    var body: some View {
        Group {
            if let g = store.game(gameID) {
                content(g)
            } else {
                ContentUnavailableView("Game deleted", systemImage: "trash", description: Text("This game isn't saved anymore."))
            }
        }
        .background(Backdrop(intensity: 0.6))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .onAppear { store.resumeIfNeeded(gameID) }
    }

    // MARK: Layout

    @ViewBuilder
    private func content(_ g: ChessGameRecord) -> some View {
        let positions = store.positions(gameID)
        let last = positions.count - 1
        let ply = min(viewPly ?? last, last)
        let pos = positions[ply]
        let live = ply == last
        let whiteBottom = (g.settings.playerColor == .white) != flipped
        let canMove = live && store.isPlayersTurn(gameID)

        VStack(spacing: 10) {
            PlayerRow(game: g, color: whiteBottom ? .black : .white, position: pos,
                      thinking: store.thinkingGameID == gameID && live, rating: rating(for: whiteBottom ? .black : .white, g))

            HStack(spacing: 8) {
                if store.prefs.showEval {
                    EvalBar(whiteWin: whiteWin(ply), whiteBottom: whiteBottom)
                        .frame(width: 14)
                }
                BoardView(position: pos,
                          lastMove: ply > 0 ? Move(uci: g.moves[ply - 1]) : nil,
                          whiteBottom: whiteBottom,
                          movable: canMove ? g.settings.playerColor : nil) { from, to in
                    move(from, to, in: pos)
                }
            }

            PlayerRow(game: g, color: whiteBottom ? .white : .black, position: pos,
                      thinking: store.thinkingGameID == gameID && live, rating: rating(for: whiteBottom ? .white : .black, g))

            statusLine(g, ply: ply, live: live)

            MoveStrip(game: g, ply: ply, showRatings: store.prefs.showRatings) { viewPly = $0 == last ? nil : $0 }

            Spacer(minLength: 0)

            controls(g, ply: ply, last: last)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .frame(maxWidth: 600)
        .frame(maxWidth: .infinity)
        .navigationTitle(g.title.isEmpty ? "vs Carvus" : g.title)
        .toolbar { toolbar(g) }
        .onChange(of: ply) { _, p in store.ensureAnalysis(gameID, focus: p) }
        .onAppear { store.ensureAnalysis(gameID, focus: ply) }
        .onChange(of: g.isFinished) { _, done in if done { viewPly = nil; showSummary = true } }
        .confirmationDialog("Promote to", isPresented: Binding(get: { promotion != nil }, set: { if !$0 { promotion = nil } }), titleVisibility: .visible) {
            ForEach([PieceKind.queen, .rook, .bishop, .knight], id: \.self) { k in
                Button(name(k)) {
                    if let p = promotion { store.play(Move(from: p.from, to: p.to, promotion: k), in: gameID) }
                    promotion = nil
                }
            }
            Button("Cancel", role: .cancel) { promotion = nil }
        }
        .confirmationDialog("Resign this game?", isPresented: $confirmResign, titleVisibility: .visible) {
            Button("Resign", role: .destructive) { store.resign(gameID) }
        } message: { Text("It's saved either way, so you can look back at it later.") }
        .confirmationDialog("Delete this game?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete game", role: .destructive) { dismiss(); store.delete(gameID) }
        } message: { Text("Its moves and notes are removed for good.") }
        .sheet(isPresented: $showNotes) { GameNotesSheet(gameID: gameID) }
        .sheet(isPresented: $showSummary) {
            GameSummarySheet(gameID: gameID, newGame: {
                showSummary = false
                let id = store.newGame()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { state.carvusPath = [id] }
            })
            .presentationDetents([.medium, .large])
        }
    }

    @ViewBuilder
    private func statusLine(_ g: ChessGameRecord, ply: Int, live: Bool) -> some View {
        Group {
            if let error = store.engineError, live {
                Button { store.retryCarvus(gameID) } label: {
                    Label(error + " Tap to try again.", systemImage: "exclamationmark.triangle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.warn)
            } else if !live {
                Button { withAnimation(.snappy) { viewPly = nil } } label: {
                    Label(g.isFinished ? "Reviewing move \(ply) of \(g.moves.count)" : "Back to the game", systemImage: g.isFinished ? "eye" : "arrow.uturn.forward")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.ember)
            } else if g.isFinished {
                Text("\(g.resultText) · \(g.reason?.label ?? "")")
                    .foregroundStyle(Theme.ink)
            } else if let text = coachText(g) {
                Text(text).foregroundStyle(Theme.inkSoft)
            } else {
                Text(store.isPlayersTurn(gameID) ? "Your move." : "Carvus is thinking…")
                    .foregroundStyle(Theme.inkSoft)
            }
        }
        .font(.subheadline)
        .lineLimit(2)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 36)
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .glassCard(cornerRadius: 18)
        .animation(.snappy, value: g.moves.count)
    }

    private func controls(_ g: ChessGameRecord, ply: Int, last: Int) -> some View {
        GlassGroup(spacing: 10) {
            HStack(spacing: 10) {
                iconButton("arrow.up.arrow.down", "Flip board") { flipped.toggle() }
                iconButton("chevron.left", "Previous move", disabled: ply == 0) { viewPly = max(0, ply - 1) }
                iconButton("chevron.right", "Next move", disabled: ply >= last) {
                    viewPly = ply + 1 >= last ? nil : ply + 1
                }
                if !g.isFinished {
                    iconButton("arrow.uturn.backward", "Take back", disabled: !store.canTakeBack(gameID)) {
                        viewPly = nil
                        store.takeBack(gameID)
                    }
                }
                Spacer(minLength: 0)
                if g.isFinished {
                    Button { showSummary = true } label: { Label("Summary", systemImage: "chart.bar.xaxis") }
                        .primaryAction()
                } else {
                    Button { confirmResign = true } label: { Label("Resign", systemImage: "flag") }
                        .secondaryAction()
                }
            }
        }
    }

    private func iconButton(_ icon: String, _ label: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .glassCircle()
        }
        .buttonStyle(.plain)
        .foregroundStyle(disabled ? Theme.inkSoft.opacity(0.5) : Theme.ink)
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    @ToolbarContentBuilder
    private func toolbar(_ g: ChessGameRecord) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button { showNotes = true } label: { Label(g.notes.isEmpty ? "Add notes" : "Notes", systemImage: "note.text") }
                ShareLink(item: g.pgn) { Label("Share PGN", systemImage: "square.and.arrow.up") }
                Button { UIPasteboard.general.string = g.pgn } label: { Label("Copy PGN", systemImage: "doc.on.doc") }
                Divider()
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete game", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("Game options")
        }
    }

    // MARK: Helpers

    private func move(_ from: Int, _ to: Int, in pos: Position) {
        let options = pos.legalMoves().filter { $0.from == from && $0.to == to }
        guard let first = options.first else { return }
        if options.count > 1 || first.promotion != nil {
            promotion = PendingPromotion(from: from, to: to)
        } else {
            store.play(first, in: gameID)
        }
    }

    /// Carvus's view of the position on screen; while it's still thinking, the last known one.
    private func whiteWin(_ ply: Int) -> Double {
        for k in stride(from: ply, through: 0, by: -1) {
            if let w = store.whiteScore(gameID, index: k) { return w }
        }
        return 0.5
    }

    /// Your rating sits by your name; Carvus's stays quiet in its own row.
    private func rating(for color: PieceColor, _ g: ChessGameRecord) -> String? {
        if color == g.settings.playerColor {
            return store.playerRating.map { "~\($0.elo)" }
        }
        return nil
    }

    private func coachText(_ g: ChessGameRecord) -> String? {
        guard store.prefs.showRatings else { return nil }
        // Your most recent move.
        let startWhite = (Position(fen: g.startFEN)?.turn ?? .white) == .white
        guard let ply = g.moves.indices.last(where: { (($0 % 2 == 0) == startWhite) == (g.settings.playerColor == .white) }),
              ply < g.ratings.count, let r = g.ratings[ply] else { return nil }
        let best = r.bestSAN ?? "another move"
        switch r.rating {
        case .best: return "\(g.sans[ply]) was the best move."
        case .excellent: return "\(g.sans[ply]), excellent."
        case .good: return "\(g.sans[ply]), a good solid move."
        case .only: return "\(g.sans[ply]) was the only move. Well found."
        case .inaccuracy: return "\(g.sans[ply]) was a bit loose. \(best) was a little better."
        case .mistake: return "\(g.sans[ply]) was a mistake. \(best) was stronger."
        case .blunder: return "\(g.sans[ply]) was a blunder. \(best) would have held."
        case .miss: return "Missed chance: \(best) was winning."
        }
    }

    private func name(_ k: PieceKind) -> String {
        switch k {
        case .queen: return "Queen"
        case .rook: return "Rook"
        case .bishop: return "Bishop"
        case .knight: return "Knight"
        default: return ""
        }
    }
}

// MARK: - Pieces around the board

struct PlayerRow: View {
    let game: ChessGameRecord
    let color: PieceColor
    let position: Position
    var thinking: Bool
    var rating: String?

    private var isPlayer: Bool { color == game.settings.playerColor }
    private var lastThink: Double? { game.thinkMs.last(where: { $0 != nil }) ?? nil }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(color == .white ? Color.white : BoardTheme.ink)
                Circle().strokeBorder(Theme.line, lineWidth: 1)
                if isPlayer {
                    Image(systemName: "person.fill").foregroundStyle(color == .white ? BoardTheme.ink : .white).font(.footnote)
                } else {
                    Text("C").font(Theme.wordmark(15)).foregroundStyle(color == .white ? BoardTheme.ink : .white)
                }
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(isPlayer ? "You" : "Carvus").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                    if let rating {
                        Text(rating).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(Theme.ember)
                    }
                    if !isPlayer, let ms = lastThink {
                        Text("thought for \(ms < 1000 ? "\(Int(ms)) ms" : String(format: "%.1f s", ms / 1000))")
                            .font(.caption2.monospacedDigit()).foregroundStyle(Theme.inkSoft)
                    }
                }
                captured
            }
            Spacer(minLength: 0)
            if !isPlayer && thinking && position.turn == color {
                ThinkingDots()
            }
        }
        .frame(height: 34)
    }

    /// Pieces this side has taken, plus the material lead.
    private var captured: some View {
        let them = color.opposite
        let start: [PieceKind: Int] = [.queen: 1, .rook: 2, .bishop: 2, .knight: 2, .pawn: 8]
        var counts: [PieceKind: Int] = [:]
        for p in position.board.compactMap({ $0 }) where p.color == them { counts[p.kind, default: 0] += 1 }
        let taken = [PieceKind.queen, .rook, .bishop, .knight, .pawn].flatMap { k in
            Array(repeating: k, count: max(0, (start[k] ?? 0) - (counts[k] ?? 0)))
        }
        let lead = position.material(color) - position.material(them)
        return HStack(spacing: -3) {
            ForEach(Array(taken.enumerated()), id: \.offset) { _, k in
                PieceGlyph(piece: Piece(kind: k, color: them), size: 16).shadow(radius: 0)
            }
            if lead > 0 {
                Text("+\(lead)").font(.caption2.weight(.semibold)).foregroundStyle(Theme.inkSoft).padding(.leading, 6)
            }
        }
        .frame(height: 16)
    }
}

struct ThinkingDots: View {
    @State private var on = false
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { i in
                Circle().fill(Theme.ember).frame(width: 6, height: 6)
                    .opacity(on ? 1 : 0.25)
                    .animation(.easeInOut(duration: 0.5).repeatForever().delay(Double(i) * 0.15), value: on)
            }
        }
        .onAppear { on = true }
        .accessibilityLabel("Carvus is thinking")
    }
}

/// Who's ahead, in Carvus's eyes. Your side is at the bottom.
struct EvalBar: View {
    let whiteWin: Double
    let whiteBottom: Bool

    var body: some View {
        GeometryReader { geo in
            let w = min(0.97, max(0.03, whiteWin))
            let whiteHeight = geo.size.height * w
            ZStack(alignment: whiteBottom ? .bottom : .top) {
                BoardTheme.ink
                Color.white.frame(height: whiteHeight)
            }
            .overlay(alignment: .center) {
                Rectangle().fill(Theme.ember.opacity(0.6)).frame(height: 1)
            }
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 0.5))
            .animation(.snappy(duration: 0.4), value: w)
        }
        .accessibilityElement()
        .accessibilityLabel("Evaluation")
        .accessibilityValue(EvalBar.text(whiteWin: whiteWin))
    }

    /// "+1.3" / "−0.4" in pawns, from the spec's mapping (cp = ln(s/(1−s)) / 0.00368208, ±1500).
    static func text(whiteWin: Double) -> String {
        if whiteWin >= 1 { return "White wins" }
        if whiteWin <= 0 { return "Black wins" }
        let cp = max(-1500, min(1500, log(whiteWin / (1 - whiteWin)) / 0.00368208))
        return cp >= 0 ? String(format: "+%.1f", cp / 100) : String(format: "−%.1f", -cp / 100)
    }
}

/// Every move so far, scrollable. Tap one to look at that position.
struct MoveStrip: View {
    let game: ChessGameRecord
    let ply: Int
    var showRatings: Bool
    var select: (Int) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    if game.sans.isEmpty {
                        Text(game.settings.playerColor == .white ? "You have White. Make the first move." : "You have Black. Carvus opens.")
                            .font(.footnote).foregroundStyle(Theme.inkSoft).padding(.horizontal, 6)
                    }
                    ForEach(Array(game.sans.enumerated()), id: \.offset) { i, san in
                        chip(i, san).id(i)
                    }
                }
                .padding(.horizontal, 4)
            }
            .frame(height: 34)
            .onChange(of: ply) { _, p in withAnimation(.snappy) { proxy.scrollTo(max(0, p - 1), anchor: .center) } }
            .onChange(of: game.sans.count) { _, n in withAnimation(.snappy) { proxy.scrollTo(max(0, n - 1), anchor: .trailing) } }
            .onAppear { proxy.scrollTo(max(0, ply - 1), anchor: .center) }
        }
    }

    private func chip(_ i: Int, _ san: String) -> some View {
        let startBlack = (Position(fen: game.startFEN)?.turn ?? .white) == .black
        let p = i + (startBlack ? 1 : 0)
        let number = (Position(fen: game.startFEN)?.fullmove ?? 1) + p / 2
        let selected = ply == i + 1
        let r = i < game.ratings.count ? game.ratings[i] : nil
        return Button { select(i + 1) } label: {
            HStack(spacing: 3) {
                if p % 2 == 0 { Text("\(number).").foregroundStyle(Theme.inkSoft) }
                Text(san).foregroundStyle(selected ? Color.white : Theme.ink)
                if showRatings, let r, r.rating != .good {
                    Text(r.rating.symbol).foregroundStyle(selected ? Color.white : r.rating.color).font(.caption2.weight(.bold))
                }
            }
            .font(.footnote.weight(.medium).monospacedDigit())
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(selected ? Theme.ember : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

extension MoveRating {
    var color: Color {
        switch self {
        case .best, .excellent: return Theme.moss
        case .good: return Theme.inkSoft
        case .only: return Color(red: 0.32, green: 0.52, blue: 0.78)
        case .inaccuracy: return Color(red: 0.83, green: 0.62, blue: 0.18)
        case .mistake: return Theme.warn
        case .blunder, .miss: return Color(red: 0.80, green: 0.22, blue: 0.20)
        }
    }
}
