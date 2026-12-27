import SwiftUI
import UniformTypeIdentifiers

/// The Carvus tab: your rating, a new game, and every saved game.
struct CarvusHomeView: View {
    @Environment(AppState.self) private var state
    @State private var showSettings = false
    @State private var renaming: ChessGameRecord?
    @State private var renameText = ""
    @State private var deleting: ChessGameRecord?
    @State private var webGame: WebGame?
    @State private var deletingOther: OtherGame?
    @State private var showSignIn = false

    struct WebGame: Identifiable { let title: String; let page: String; var id: String { page } }

    private var store: CarvusStore { state.carvus }
    /// Website games other than chess (Dropline, Liar's Dice, Slipstream…), from the server's config.
    private var siteGames: [SiteGameEntry] { (state.account.config?.games ?? []).filter { $0.id != "chess" } }

    var body: some View {
        @Bindable var state = state
        NavigationStack(path: $state.carvusPath) {
            List {
                Section {
                    RatingHero()
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    NewGameCard(start: start)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }

                if !siteGames.isEmpty {
                    Section {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(siteGames) { g in siteGameCard(g) }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 4)
                        }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    } header: {
                        Text("More games on the website")
                    } footer: {
                        if !state.account.isSignedIn { Text("Sign in under Settings to play these and keep them in your library.") }
                    }
                }

                if !store.inProgress.isEmpty {
                    Section("Still going") {
                        ForEach(store.inProgress) { g in row(g) }
                    }
                }

                Section {
                    if store.finished.isEmpty {
                        Text("Finished games land here with their moves, ratings and your notes.")
                            .font(.footnote)
                            .foregroundStyle(Theme.inkSoft)
                            .listRowBackground(Color.clear)
                    }
                    ForEach(store.finished) { g in row(g) }
                } header: {
                    HStack {
                        Text("Saved games")
                        Spacer()
                        let r = store.record
                        if !store.finished.isEmpty {
                            Text("\(r.wins)W · \(r.draws)D · \(r.losses)L").monospacedDigit()
                        }
                    }
                } footer: {
                    syncFooter
                }

                if !store.otherGames.isEmpty {
                    Section("Your other games") {
                        ForEach(store.otherGames) { g in otherRow(g) }
                    }
                }
            }
            .refreshable { await store.sync() }
            .task { await store.sync() }
            .scrollContentBackground(.hidden)
            .background(Backdrop())
            .navigationTitle("Games")
            .navigationDestination(for: UUID.self) { id in CarvusGameView(gameID: id) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("Carvus settings")
                }
            }
            .sheet(isPresented: $showSettings) { CarvusSettingsSheet() }
            .sheet(isPresented: $showSignIn) { SignInSheet() }
            .fullScreenCover(item: $webGame) { g in SiteGameScreen(title: g.title, page: g.page) }
            .confirmationDialog("Delete this game?", isPresented: Binding(get: { deletingOther != nil }, set: { if !$0 { deletingOther = nil } }), titleVisibility: .visible) {
                Button("Delete game", role: .destructive) { if let g = deletingOther { withAnimation { store.deleteOther(g) } }; deletingOther = nil }
            } message: { Text("It's removed from your library. The website can bring it back for an hour.") }
            .alert("Rename game", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Title", text: $renameText)
                Button("Save") { if let g = renaming { store.rename(g.id, to: renameText) }; renaming = nil }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
            .confirmationDialog("Delete this game?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Delete game", role: .destructive) { if let g = deleting { withAnimation { store.delete(g.id) } }; deleting = nil }
            } message: { Text("Its moves and notes are removed for good.") }
        }
    }

    @ViewBuilder
    private var syncFooter: some View {
        if state.account.isSignedIn {
            switch store.syncStatus {
            case .syncing: Label("Syncing with your account…", systemImage: "arrow.triangle.2.circlepath")
            case .failed(let m): Label("Not synced: \(m)", systemImage: "exclamationmark.icloud").foregroundStyle(Theme.warn)
            case .ok: Label("Synced with guythatlives.net", systemImage: "checkmark.icloud")
            case .idle: EmptyView()
            }
        } else if !store.games.isEmpty {
            Text("Saved on this phone. Sign in to keep them in your website library too.")
        }
    }

    private func siteGameCard(_ g: SiteGameEntry) -> some View {
        let playable = g.ready && g.page != nil
        return Button {
            guard playable, let page = g.page else { return }
            if state.account.isSignedIn { webGame = WebGame(title: g.title ?? g.name, page: page) } else { showSignIn = true }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: Self.icon(for: g.id))
                    .font(.title2)
                    .foregroundStyle(playable ? Theme.ember : Theme.inkSoft)
                Spacer(minLength: 0)
                Text(g.title ?? g.name)
                    .font(.headline)
                    .foregroundStyle(playable ? Theme.ink : Theme.inkSoft)
                    .lineLimit(1)
                Text(playable ? (state.account.isSignedIn ? "Play" : "Sign in to play") : "Not ready yet")
                    .font(.caption)
                    .foregroundStyle(Theme.inkSoft)
            }
            .padding(14)
            .frame(width: 150, height: 120, alignment: .leading)
            .glassCard(cornerRadius: 20, interactive: playable)
            .opacity(playable ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .disabled(!playable)
        .accessibilityLabel("\(g.title ?? g.name), \(playable ? "play on the website" : "not ready yet")")
    }

    static func icon(for game: String) -> String {
        switch game {
        case "dropline": return "circle.grid.3x3.fill"
        case "liars-dice": return "dice"
        case "slipstream": return "wind"
        default: return "gamecontroller"
        }
    }

    static func gameName(_ id: String) -> String {
        switch id {
        case "dropline": return "Dropline"
        case "liars-dice": return "Liar's Dice"
        case "slipstream": return "Slipstream"
        default: return id.capitalized
        }
    }

    private func otherRow(_ g: OtherGame) -> some View {
        Button {
            webGame = WebGame(title: "Your games", page: "/games/saved")
        } label: {
            HStack(spacing: 12) {
                Image(systemName: Self.icon(for: g.game))
                    .foregroundStyle(Theme.ember)
                    .frame(width: 34, height: 34)
                    .background(Theme.ember.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(g.title.isEmpty ? Self.gameName(g.game) : g.title)
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                    Text([Self.gameName(g.game), g.updated.formatted(date: .abbreviated, time: .shortened), g.result == "*" ? "in progress" : g.result]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Theme.inkSoft).lineLimit(1)
                }
                Spacer(minLength: 0)
                if g.star { Image(systemName: "star.fill").foregroundStyle(Theme.ember).font(.caption) }
                Image(systemName: "safari").foregroundStyle(Theme.inkSoft).font(.footnote)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Theme.card.opacity(0.7))
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { deletingOther = g } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func start() {
        let id = store.newGame()
        state.carvusPath = [id]
    }

    private func row(_ g: ChessGameRecord) -> some View {
        NavigationLink(value: g.id) { GameRow(game: g) }
            .listRowBackground(Theme.card.opacity(0.7))
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) { deleting = g } label: { Label("Delete", systemImage: "trash") }
                Button { renameText = g.title; renaming = g } label: { Label("Rename", systemImage: "pencil") }
                    .tint(Theme.inkSoft)
            }
            .contextMenu {
                Button { store.toggleStar(g.id) } label: { Label(g.star ? "Remove star" : "Star", systemImage: g.star ? "star.slash" : "star") }
                Button { renameText = g.title; renaming = g } label: { Label("Rename", systemImage: "pencil") }
                ShareLink(item: g.pgn) { Label("Share PGN", systemImage: "square.and.arrow.up") }
                Button(role: .destructive) { deleting = g } label: { Label("Delete", systemImage: "trash") }
            }
    }
}

// MARK: - Rating

/// Your rating, front and centre. Carvus's sits underneath, small.
struct RatingHero: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let store = state.carvus
        VStack(alignment: .leading, spacing: 10) {
            Text("YOUR ESTIMATED ELO")
                .font(.caption.weight(.semibold))
                .tracking(1.2)
                .foregroundStyle(Theme.inkSoft)
            if let r = store.playerRating {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(r.elo)")
                        .font(.system(size: 54, weight: .bold, design: .serif))
                        .foregroundStyle(Theme.ink)
                        .contentTransition(.numericText())
                        .monospacedDigit()
                    Text("± \(r.plusMinus)")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(Theme.inkSoft)
                    if r.provisional {
                        Text("Provisional")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.ember)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Theme.ember.opacity(0.12), in: Capsule())
                    }
                }
                Text("From your move accuracy over \(r.games == 1 ? "one game" : "your last \(r.games) games"), judged by Carvus's own analysis. A rough guide, not an official rating.")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
            } else {
                Text("Play a game to find out")
                    .font(.system(size: 28, weight: .bold, design: .serif))
                    .foregroundStyle(Theme.ink)
                Text("Finish a game with 10 or more moves and Carvus turns your move accuracy into an Elo estimate.")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
            }
            if let c = store.carvusRating {
                Text("Carvus has been playing at about \(c).")
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSoft.opacity(0.8))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .glassCard(cornerRadius: 24, tint: Theme.ember)
    }
}

// MARK: - New game

struct NewGameCard: View {
    @Environment(AppState.self) private var state
    var start: () -> Void

    var body: some View {
        @Bindable var store = state.carvus
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("New game").font(.headline).foregroundStyle(Theme.ink)
                Spacer()
                Text(styleName(store.prefs.target)).font(.footnote).foregroundStyle(Theme.inkSoft)
            }
            Picker("Your side", selection: $store.prefs.color) {
                ForEach(ColorChoice.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)

            if state.account.isSignedIn && !store.serverChessModels.isEmpty {
                HStack {
                    Text("Opponent").font(.subheadline).foregroundStyle(Theme.ink)
                    Spacer()
                    Picker("Opponent", selection: $store.prefs.serverModelFile) {
                        Text("Carvus on this phone").tag(String?.none)
                        ForEach(store.serverChessModels) { m in
                            Text(store.serverChessModels.count > 1 ? "\(m.name) · website" : "Carvus on the website").tag(String?.some(m.file))
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(Theme.ember)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Slider(value: $store.prefs.target, in: 0.5...0.7, step: 0.01)
                HStack {
                    Text("Keeps it level").font(.caption2)
                    Spacer()
                    Text("Pushes harder").font(.caption2)
                }
                .foregroundStyle(Theme.inkSoft)
            }

            Button(action: start) { WideLabel(title: "Play Carvus", systemImage: "play.fill") }
                .primaryAction()
        }
        .padding(16)
        .glassCard(cornerRadius: 22)
    }

    private func styleName(_ t: Double) -> String {
        switch t {
        case ..<0.54: return "Friendly"
        case ..<0.61: return "Balanced"
        case ..<0.66: return "Sharp"
        default: return "Fierce"
        }
    }
}

// MARK: - Rows

struct GameRow: View {
    let game: ChessGameRecord

    var body: some View {
        HStack(spacing: 12) {
            ResultBadge(game: game)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(game.title.isEmpty ? defaultTitle : game.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if game.star { Image(systemName: "star.fill").font(.caption2).foregroundStyle(Theme.ember) }
                    if game.settings.server != nil { Image(systemName: "globe").font(.caption2).foregroundStyle(Theme.inkSoft) }
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(Theme.inkSoft)
                    .lineLimit(1)
                if !game.notes.isEmpty {
                    Label(game.notes, systemImage: "note.text")
                        .font(.caption)
                        .foregroundStyle(Theme.inkSoft)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let elo = game.eloPlayer {
                VStack(alignment: .trailing, spacing: 0) {
                    Text("\(elo)").font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(Theme.ember)
                    Text("played like").font(.caption2).foregroundStyle(Theme.inkSoft)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var defaultTitle: String {
        "\(game.settings.playerColor == .white ? "White" : "Black") vs Carvus"
    }

    private var detail: String {
        var parts = [game.updatedAt.formatted(date: .abbreviated, time: .shortened), "\(game.moveCount) moves"]
        if let reason = game.reason { parts.append(reason.label.lowercased()) }
        return parts.joined(separator: " · ")
    }
}

struct ResultBadge: View {
    let game: ChessGameRecord
    var body: some View {
        let (text, color): (String, Color) = {
            guard game.isFinished else { return ("…", Theme.inkSoft) }
            switch game.playerWon {
            case .some(true): return ("W", Theme.moss)
            case .some(false): return ("L", Theme.warn)
            case .none: return ("½", Theme.inkSoft)
            }
        }()
        Text(text)
            .font(.subheadline.weight(.bold))
            .foregroundStyle(color)
            .frame(width: 34, height: 34)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Sheets

struct GameNotesSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let gameID: UUID
    @State private var title = ""
    @State private var notes = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section("Title") {
                    TextField("e.g. The one where I found the fork", text: $title)
                }
                Section("Notes") {
                    TextField("What happened, what to try next time…", text: $notes, axis: .vertical)
                        .lineLimit(6...16)
                        .focused($focused)
                }
            }
            .navigationTitle("Notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        state.carvus.rename(gameID, to: title)
                        state.carvus.setNotes(gameID, notes)
                        dismiss()
                    }
                }
            }
            .onAppear {
                let g = state.carvus.game(gameID)
                title = g?.title ?? ""
                notes = g?.notes ?? ""
                focused = notes.isEmpty
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct GameSummarySheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let gameID: UUID
    var newGame: () -> Void
    @State private var showNotes = false

    var body: some View {
        NavigationStack {
            if let g = state.carvus.game(gameID) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(g.resultText).font(Theme.wordmark(30)).foregroundStyle(Theme.ink)
                            Text("\(g.reason?.label ?? "") after \(g.moveCount) moves").font(.subheadline).foregroundStyle(Theme.inkSoft)
                        }

                        yourCard(g)

                        if g.evals.contains(where: { $0 != nil }) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("How it went").font(.headline).foregroundStyle(Theme.ink)
                                    Spacer()
                                    if let close = g.closeShare {
                                        Text("Close for \(Int((close * 100).rounded()))% of the game").font(.caption).foregroundStyle(Theme.inkSoft)
                                    }
                                }
                                EvalGraph(game: g).frame(height: 90)
                            }
                            .padding(16)
                            .glassCard(cornerRadius: 20)
                        }

                        momentCounts(g)

                        HStack(spacing: 10) {
                            Button { showNotes = true } label: { WideLabel(title: g.notes.isEmpty ? "Add notes" : "Edit notes", systemImage: "note.text") }
                                .secondaryAction()
                            Button(action: newGame) { WideLabel(title: "Play again", systemImage: "arrow.clockwise") }
                                .primaryAction()
                        }
                    }
                    .padding(20)
                }
                .background(Backdrop(intensity: 0.5))
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Review") { dismiss() } }
                }
                .sheet(isPresented: $showNotes) { GameNotesSheet(gameID: gameID) }
            }
        }
    }

    /// Your numbers big; Carvus's in one quiet line.
    private func yourCard(_ g: ChessGameRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("YOU PLAYED LIKE").font(.caption.weight(.semibold)).tracking(1).foregroundStyle(Theme.inkSoft)
                    if let elo = g.eloPlayer {
                        Text("\(elo)").font(.system(size: 44, weight: .bold, design: .serif)).foregroundStyle(Theme.ember).monospacedDigit()
                    } else {
                        Text(g.accuracyPlayer == nil && g.moves.count >= 2 ? "Checking moves…" : "Too short to rate")
                            .font(.title3.weight(.semibold)).foregroundStyle(Theme.ink)
                    }
                }
                Spacer()
                if let acc = g.accuracyPlayer {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("ACCURACY").font(.caption.weight(.semibold)).tracking(1).foregroundStyle(Theme.inkSoft)
                        Text("\(Int(acc.rounded()))%").font(.title.weight(.bold).monospacedDigit()).foregroundStyle(Theme.ink)
                    }
                }
            }
            if let c = g.eloCarvus, let ca = g.accuracyCarvus {
                Text("Carvus: \(Int(ca.rounded()))% accuracy, played at about \(c).")
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSoft.opacity(0.8))
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 20, tint: Theme.ember)
    }

    private func momentCounts(_ g: ChessGameRecord) -> some View {
        let startWhite = (Position(fen: g.startFEN)?.turn ?? .white) == .white
        let mine = g.ratings.enumerated().compactMap { i, r -> MoveRating? in
            ((i % 2 == 0) == startWhite) == (g.settings.playerColor == .white) ? r?.rating : nil
        }
        let kinds: [MoveRating] = [.best, .excellent, .good, .inaccuracy, .mistake, .blunder, .miss]
        return VStack(alignment: .leading, spacing: 8) {
            Text("Your moves").font(.headline).foregroundStyle(Theme.ink)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
                ForEach(kinds, id: \.self) { k in
                    let n = mine.filter { $0 == k }.count
                    HStack(spacing: 6) {
                        Text(k.symbol).font(.caption.weight(.bold)).foregroundStyle(k.color).frame(width: 20)
                        Text(k.label).font(.caption).foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                        Text("\(n)").font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(n == 0 ? Theme.inkSoft : Theme.ink)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(Theme.sunk.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 20)
    }
}

/// Your winning chance across the game (top = you're winning).
struct EvalGraph: View {
    let game: ChessGameRecord

    var body: some View {
        let mine = game.settings.playerColor == .white
        let points = [0.5] + game.evals.map { e in e.map { mine ? $0 : 1 - $0 } ?? 0.5 }
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let step = points.count > 1 ? w / CGFloat(points.count - 1) : w
            let line = Path { p in
                for (i, v) in points.enumerated() {
                    let pt = CGPoint(x: CGFloat(i) * step, y: h * (1 - CGFloat(v)))
                    i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                }
            }
            ZStack {
                Rectangle().fill(Theme.line).frame(height: 1).position(x: w / 2, y: h / 2)
                line.stroke(Theme.ember, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                Path { p in
                    p.addPath(line)
                    p.addLine(to: CGPoint(x: CGFloat(points.count - 1) * step, y: h))
                    p.addLine(to: CGPoint(x: 0, y: h))
                    p.closeSubpath()
                }
                .fill(LinearGradient(colors: [Theme.ember.opacity(0.25), .clear], startPoint: .top, endPoint: .bottom))
            }
        }
        .accessibilityLabel("Your winning chance over the game")
    }
}

// MARK: - Settings

struct CarvusSettingsSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var store = state.carvus
        NavigationStack {
            Form {
                Section {
                    Toggle("Eval bar", isOn: $store.prefs.showEval)
                    Toggle("Rate my moves", isOn: $store.prefs.showRatings)
                } footer: {
                    Text("The eval bar and ratings come from Carvus itself, looking a few moves ahead.")
                }
                Section {
                    Picker("Play to win from", selection: $store.prefs.playToWinFrom) {
                        Text("Never").tag(Int?.none)
                        ForEach([20, 30, 40, 60], id: \.self) { Text("Move \($0)").tag(Int?.some($0)) }
                    }
                } footer: {
                    Text("Normally Carvus keeps the game close. From this move on it stops holding back.")
                }
                ModelSection()
            }
            .navigationTitle("Carvus")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Which Carvus model is running, its self-test, and swapping in a newer one.
struct ModelSection: View {
    @Environment(AppState.self) private var state
    @State private var importing = false

    var body: some View {
        let store = state.carvus
        let m = store.model
        Section {
            LabeledContent("Brain", value: store.engineName)
            if m.source != .none {
                LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: m.sizeBytes, countStyle: .file))
                HStack {
                    Text("Self-test")
                    Spacer()
                    switch m.check {
                    case .none: ProgressView().controlSize(.small)
                    case .passed(let n): Label("\(n) of 10 positions", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.moss)
                    case .failed: Label("Failed", systemImage: "xmark.octagon.fill").foregroundStyle(Theme.warn)
                    }
                }
                .font(.subheadline)
            }
            if case .failed(let why) = m.check { Text(why).font(.footnote).foregroundStyle(Theme.warn) }
            if let e = m.error { Text(e).font(.footnote).foregroundStyle(Theme.warn) }
            Button { importing = true } label: { Label("Load a newer model (.onnx)", systemImage: "square.and.arrow.down") }
            if m.source == .imported {
                Button(role: .destructive) { store.useBundledModel() } label: { Label("Go back to the built-in Carvus v1", systemImage: "arrow.uturn.backward") }
            }
            LabeledContent("Stockfish", value: "Not on the phone")
        } header: {
            Text("Engine")
        } footer: {
            Text("Carvus runs fully on this phone. Carvus v1 is built in. Load a newer .onnx here when one is trained; saved games keep their ratings.")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .item]) { result in
            if case .success(let url) = result { store.importModel(from: url) }
        }
    }
}
