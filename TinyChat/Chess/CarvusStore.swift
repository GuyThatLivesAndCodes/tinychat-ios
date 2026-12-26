import Foundation
import Observation

/// A thread-safe "stop" flag for engine work running off the main thread.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func cancel() { lock.lock(); value = true; lock.unlock() }
}

enum ColorChoice: String, Codable, CaseIterable, Identifiable {
    case white, black, random
    var id: String { rawValue }
    var label: String {
        switch self {
        case .white: return "White"
        case .black: return "Black"
        case .random: return "Surprise me"
        }
    }
}

struct CarvusPrefs: Codable, Equatable {
    /// Carvus's target winning chance. 0.50 = dead level, 0.70 = it pushes hard.
    var target: Double = 0.58
    var playToWinFrom: Int?
    var color: ColorChoice = .white
    var showEval = true
    var showRatings = true
}

/// Your games against Carvus: play, save, notes, ratings.
@MainActor
@Observable
final class CarvusStore {
    private(set) var games: [ChessGameRecord] = [] { didSet { scheduleSave() } }
    var prefs = CarvusPrefs() { didSet { savePrefs() } }

    /// The game Carvus is thinking in right now, if any.
    private(set) var thinkingGameID: UUID?
    /// The analysis in progress (eval bar shows each depth as it lands).
    private(set) var live: LiveAnalysis?
    var engineError: String?
    private(set) var model: CarvusModelInfo = .none

    struct LiveAnalysis: Equatable { var gameID: UUID; var index: Int; var line: AnalysisLine }

    @ObservationIgnored private(set) var brain = CarvusBrain(evaluator: ClassicEvaluator())
    @ObservationIgnored private var moveToken = 0
    @ObservationIgnored private var jobs: [(id: UUID, index: Int)] = []
    @ObservationIgnored private var running: (id: UUID, index: Int, flag: CancelFlag)?
    @ObservationIgnored private var cache: [UUID: (moves: [String], positions: [Position])] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var loadingPrefs = false

    init() {
        load()
        loadPrefs()
        loadModel()
    }

    var engineName: String { brain.evaluator.name }

    // MARK: Lookup

    func game(_ id: UUID) -> ChessGameRecord? { games.first { $0.id == id } }
    private func index(_ id: UUID) -> Int? { games.firstIndex { $0.id == id } }

    var inProgress: [ChessGameRecord] { games.filter { !$0.isFinished } }
    var finished: [ChessGameRecord] { games.filter(\.isFinished) }

    func positions(_ id: UUID) -> [Position] {
        guard let g = game(id) else { return [.start] }
        if let c = cache[id], c.moves == g.moves { return c.positions }
        let p = g.positions()
        cache[id] = (g.moves, p)
        return p
    }

    func isPlayersTurn(_ id: UUID) -> Bool {
        guard let g = game(id), !g.isFinished, thinkingGameID != id else { return false }
        return positions(id).last?.turn == g.settings.playerColor
    }

    func canTakeBack(_ id: UUID) -> Bool {
        guard let g = game(id), !g.isFinished else { return false }
        let pos = positions(id)
        // Needs at least one of your own moves on the board.
        return pos.dropLast().contains { $0.turn == g.settings.playerColor }
    }

    // MARK: Ratings

    /// Your estimated Elo from recent finished games (spec: last 10 with 10+ moves, weighted by moves).
    var playerRating: (elo: Int, plusMinus: Int, games: Int, provisional: Bool)? {
        let games = finished.sorted { $0.updatedAt < $1.updatedAt }
            .compactMap { g in g.accuracyPlayer.map { (accuracy: $0, moves: g.playerMovesRated) } }
        return CarvusRatings.estimate(games).map { ($0.elo, $0.plusMinus, $0.games, $0.games < 3) }
    }

    /// How hard Carvus has been playing lately (kept quiet in the UI on purpose).
    var carvusRating: Int? {
        let games = finished.sorted { $0.updatedAt < $1.updatedAt }
            .compactMap { g in g.accuracyCarvus.map { (accuracy: $0, moves: g.playerMovesRated) } }
        return CarvusRatings.estimate(games)?.elo
    }

    var record: (wins: Int, draws: Int, losses: Int) {
        var w = 0, d = 0, l = 0
        for g in finished {
            switch g.playerWon {
            case .some(true): w += 1
            case .some(false): l += 1
            case .none: d += 1
            }
        }
        return (w, d, l)
    }

    // MARK: Playing

    @discardableResult
    func newGame() -> UUID {
        var g = ChessGameRecord()
        let color: PieceColor
        switch prefs.color {
        case .white: color = .white
        case .black: color = .black
        case .random: color = Bool.random() ? .white : .black
        }
        g.settings = CarvusGameSettings(target: prefs.target, playToWinFrom: prefs.playToWinFrom, playerColor: color)
        g.engineName = engineName
        games.insert(g, at: 0)
        enqueue(g.id, 0)
        resumeIfNeeded(g.id)
        return g.id
    }

    func play(_ m: Move, in id: UUID) {
        guard isPlayersTurn(id), let i = index(id), let p = positions(id).last, p.legalMoves().contains(m) else { return }
        append(m, at: i, from: p)
        if !checkEnd(id) { askCarvus(id) }
    }

    /// If it's Carvus's move (new game as Black, or reopened mid-game), let it play.
    func resumeIfNeeded(_ id: UUID) {
        guard let g = game(id), !g.isFinished, thinkingGameID != id,
              positions(id).last?.turn != g.settings.playerColor else { return }
        askCarvus(id)
    }

    func takeBack(_ id: UUID) {
        guard canTakeBack(id), let i = index(id) else { return }
        moveToken += 1
        if thinkingGameID == id { thinkingGameID = nil }
        let color = games[i].settings.playerColor
        while !games[i].moves.isEmpty {
            let moverWasPlayer = positions(id).dropLast().last?.turn == color
            games[i].moves.removeLast()
            games[i].sans.removeLast()
            if !games[i].ratings.isEmpty { games[i].ratings.removeLast() }
            if moverWasPlayer { break }
        }
        games[i].updatedAt = Date()
        if games[i].posEvals.count > games[i].moves.count + 1 { games[i].posEvals.removeLast(games[i].posEvals.count - games[i].moves.count - 1) }
        dropJobs(for: id, from: games[i].moves.count + 1)
        resumeIfNeeded(id)
    }

    func resign(_ id: UUID) {
        guard let i = index(id), !games[i].isFinished else { return }
        moveToken += 1
        if thinkingGameID == id { thinkingGameID = nil }
        games[i].result = games[i].settings.playerColor == .white ? .blackWins : .whiteWins
        games[i].reason = .resigned
        games[i].updatedAt = Date()
        recompute(i)
    }

    // MARK: Saved games

    func rename(_ id: UUID, to title: String) {
        guard let i = index(id) else { return }
        games[i].title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func setNotes(_ id: UUID, _ notes: String) {
        guard let i = index(id), games[i].notes != notes else { return }
        games[i].notes = notes
    }

    func delete(_ id: UUID) {
        if thinkingGameID == id { moveToken += 1; thinkingGameID = nil }
        dropJobs(for: id, from: 0)
        games.removeAll { $0.id == id }
        cache[id] = nil
    }

    // MARK: Analysis (eval bar, ratings, Elo)

    /// Carvus's score for White at a position, if known (final, or the live depth).
    func whiteScore(_ id: UUID, index: Int) -> Double? {
        if let g = game(id), index < g.posEvals.count, let e = g.posEvals[index] { return e.white }
        if let l = live, l.gameID == id, l.index == index { return l.line.whiteWin }
        return nil
    }

    /// Makes sure every position of a game gets analysed; the one on screen goes first.
    func ensureAnalysis(_ id: UUID, focus: Int) {
        guard let g = game(id) else { return }
        for k in 0...g.moves.count where k >= g.posEvals.count || g.posEvals[k] == nil {
            if !jobs.contains(where: { $0.id == id && $0.index == k }) && !(running?.id == id && running?.index == k) {
                jobs.insert((id, k), at: 0)
            }
        }
        if let f = jobs.firstIndex(where: { $0.id == id && $0.index == focus }) { jobs.append(jobs.remove(at: f)) }
        pump()
    }

    private func enqueue(_ id: UUID, _ index: Int) {
        jobs.removeAll { $0.id == id && $0.index == index }
        jobs.append((id, index))
        pump()
    }

    private func dropJobs(for id: UUID, from index: Int) {
        jobs.removeAll { $0.id == id && $0.index >= index }
        if let r = running, r.id == id, r.index >= index { r.flag.cancel() }
        if let l = live, l.gameID == id, l.index >= index { live = nil }
    }

    /// Runs one analysis at a time, newest job first.
    private func pump() {
        guard running == nil else { return }
        while let job = jobs.popLast() {
            guard let g = game(job.id), job.index <= g.moves.count,
                  job.index >= g.posEvals.count || g.posEvals[job.index] == nil else { continue }
            let history = Array(positions(job.id).prefix(job.index + 1))
            let prefix = Array(g.moves.prefix(job.index))
            let flag = CancelFlag()
            running = (job.id, job.index, flag)
            let brain = brain
            Task.detached(priority: .utility) {
                var final: AnalysisLine?
                do {
                    try brain.analyse(history: history, cancelled: { flag.isCancelled }) { line in
                        final = line
                        let l = LiveAnalysis(gameID: job.id, index: job.index, line: line)
                        Task { @MainActor in if !flag.isCancelled { self.live = l } }
                    }
                } catch { final = nil }
                let legal = history.last?.legalMoves().count ?? 0
                await self.finishJob(job.id, job.index, prefix: prefix, line: final, legalCount: legal, flag: flag)
            }
            return
        }
    }

    private func finishJob(_ id: UUID, _ index: Int, prefix: [String], line: AnalysisLine?, legalCount: Int, flag: CancelFlag) {
        running = nil
        defer { pump() }
        guard !flag.isCancelled, let line, line.final, let i = self.index(id),
              Array(games[i].moves.prefix(index)) == prefix else { return }
        while games[i].posEvals.count <= index { games[i].posEvals.append(nil) }
        games[i].posEvals[index] = PosEval(white: line.whiteWin, best: line.bestMove?.uci, legalCount: legalCount)
        recompute(i)
    }

    // MARK: Internals

    private func append(_ m: Move, at i: Int, from p: Position) {
        let ply = games[i].moves.count
        while games[i].ratings.count < ply { games[i].ratings.append(nil) }
        games[i].moves.append(m.uci)
        games[i].sans.append(p.san(m))
        games[i].ratings.append(nil)
        games[i].updatedAt = Date()
        enqueue(games[i].id, ply + 1)
    }

    @discardableResult
    private func checkEnd(_ id: UUID) -> Bool {
        guard let i = index(id), let end = ChessRules.outcome(positions: positions(id)) else { return false }
        games[i].result = end.0
        games[i].reason = end.1
        recompute(i)
        return true
    }

    /// Re-rates every move that has analysis on both sides, then accuracy and Elo once all are in.
    private func recompute(_ i: Int) {
        var g = games[i]
        let pos = positions(g.id)
        let startWhite = pos.first?.turn != .black
        let pe = g.posEvals
        func at(_ k: Int) -> PosEval? { k >= 0 && k < pe.count ? pe[k] : nil }
        while g.ratings.count < g.moves.count { g.ratings.append(nil) }
        for k in g.moves.indices {
            guard let before = at(k), let after = at(k + 1), let played = Move(uci: g.moves[k]) else { continue }
            var r = CarvusRatings.rate(ply: k, whiteBefore: before.white, whiteAfter: after.white, whitePrev: at(k - 1)?.white,
                                       played: played, best: before.best.flatMap { Move(uci: $0) },
                                       legalCount: before.legalCount, moverIsWhite: (k % 2 == 0) == startWhite)
            if let b = before.best, b != g.moves[k], let bm = Move(uci: b), k < pos.count { r.bestSAN = pos[k].san(bm) }
            g.ratings[k] = r
        }
        let whites = (0...g.moves.count).map { at($0)?.white }
        if g.isFinished, !whites.contains(where: { $0 == nil }) {
            let w = whites.map { $0! }
            let forced = (0..<g.moves.count).map { at($0)?.legalCount == 1 }
            let playerWhite = g.settings.playerColor == .white
            let mine = CarvusRatings.accuracy(whiteEvals: w, forWhite: playerWhite, startWhite: startWhite, forced: forced)
            let his = CarvusRatings.accuracy(whiteEvals: w, forWhite: !playerWhite, startWhite: startWhite, forced: forced)
            g.accuracyPlayer = mine?.0
            g.accuracyCarvus = his?.0
            g.playerMovesRated = mine?.1 ?? 0
            // Fewer than 10 of your moves says little about strength.
            g.eloPlayer = (mine?.1 ?? 0) >= 10 ? mine.map { CarvusRatings.elo(accuracy: $0.0) } : nil
            g.eloCarvus = (his?.1 ?? 0) >= 10 ? his.map { CarvusRatings.elo(accuracy: $0.0) } : nil
            g.eloV = CarvusRatings.version
        }
        games[i] = g
    }

    private func askCarvus(_ id: UUID) {
        guard let i = index(id), !games[i].isFinished else { return }
        let history = positions(id)
        guard let p = history.last, p.turn != games[i].settings.playerColor else { return }
        moveToken += 1
        let token = moveToken
        thinkingGameID = id
        engineError = nil
        let settings = games[i].settings, count = games[i].moves.count, brain = brain
        Task.detached(priority: .userInitiated) {
            let start = Date()
            let pick = try? brain.pickMove(history: history, settings: settings).move
            // A short, human pause so moves don't snap back instantly.
            let wait = 0.5 + Double.random(in: 0...0.45) - Date().timeIntervalSince(start)
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            await self.carvusPicked(pick, token: token, id: id, count: count)
        }
    }

    private func carvusPicked(_ m: Move?, token: Int, id: UUID, count: Int) {
        guard token == moveToken else { return }
        thinkingGameID = nil
        guard let i = index(id), !games[i].isFinished, games[i].moves.count == count,
              let p = positions(id).last else { return }
        guard let m, p.legalMoves().contains(m) else {
            engineError = "Carvus couldn't find a move. Try taking back or starting over."
            return
        }
        append(m, at: i, from: p)
        checkEnd(id)
    }

    // MARK: Model

    /// Loads an imported model if there is one, else the bundled sample, else the built-in fallback.
    private func loadModel() {
        let fm = FileManager.default
        let imported = CarvusModelFiles.importedURL
        var tries: [(URL, CarvusModelInfo.Source, String)] = []
        if fm.fileExists(atPath: imported.path) {
            tries.append((imported, .imported, UserDefaults.standard.string(forKey: "carvus.modelName") ?? "carvus.onnx"))
        }
        if let b = CarvusModelFiles.bundledURL { tries.append((b, .bundled, "carvus-sample.onnx")) }
        var lastError: String?
        for (url, source, fileName) in tries {
            do {
                let e = try CarvusONNXEvaluator(modelURL: url, name: source == .bundled ? "Carvus (sample model)" : "Carvus (\(fileName))")
                brain = CarvusBrain(evaluator: e)
                let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
                model = CarvusModelInfo(source: source, fileName: fileName, sizeBytes: size, check: nil, error: lastError)
                runSelfTest(e, isSample: source == .bundled)
                return
            } catch {
                lastError = "\(fileName) didn't load: \(error.localizedDescription)"
            }
        }
        brain = CarvusBrain(evaluator: ClassicEvaluator())
        model = CarvusModelInfo(source: .none, fileName: "", sizeBytes: 0, check: nil, error: lastError)
    }

    private func runSelfTest(_ e: PositionEvaluator, isSample: Bool) {
        Task.detached(priority: .utility) {
            let result = CarvusModelFiles.selfTest(e, isSample: isSample)
            await MainActor.run { self.model.check = result }
        }
    }

    /// Copies a new .onnx in and switches to it. Old games keep their saved ratings.
    func importModel(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let dest = CarvusModelFiles.importedURL
        do {
            let tmp = dest.deletingLastPathComponent().appendingPathComponent("incoming.onnx")
            try? FileManager.default.removeItem(at: tmp)
            try FileManager.default.copyItem(at: url, to: tmp)
            // Make sure it loads before it replaces anything.
            let e = try CarvusONNXEvaluator(modelURL: tmp, name: "check")
            if case .failed(let why) = CarvusModelFiles.selfTest(e, isSample: false) { throw NSError(domain: "Carvus", code: 1, userInfo: [NSLocalizedDescriptionKey: why]) }
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            UserDefaults.standard.set(url.lastPathComponent, forKey: "carvus.modelName")
            loadModel()
        } catch {
            model.error = "Couldn't use \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    /// Goes back to the sample that ships with the app.
    func useBundledModel() {
        try? FileManager.default.removeItem(at: CarvusModelFiles.importedURL)
        UserDefaults.standard.removeObject(forKey: "carvus.modelName")
        loadModel()
    }

    // MARK: Persistence

    nonisolated private static let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("carvus-games.json")
    }()

    private struct Saved: Codable { var games: [ChessGameRecord] }

    private func load() {
        guard let data = try? Data(contentsOf: Self.fileURL),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        games = saved.games
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = Saved(games: games)
        let url = Self.fileURL
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
    }

    private func loadPrefs() {
        loadingPrefs = true
        defer { loadingPrefs = false }
        guard let data = UserDefaults.standard.data(forKey: "carvus.prefs.v1"),
              let p = try? JSONDecoder().decode(CarvusPrefs.self, from: data) else { return }
        prefs = p
    }

    private func savePrefs() {
        guard !loadingPrefs else { return }
        if let data = try? JSONEncoder().encode(prefs) { UserDefaults.standard.set(data, forKey: "carvus.prefs.v1") }
    }
}
