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
    /// Play the website's Carvus (by file name) instead of the one on this phone. nil = this phone.
    var serverModelFile: String?
}

/// A game in your website library that this app shows but doesn't play natively (Dropline, Liar's Dice…).
struct OtherGame: Identifiable, Hashable {
    var id: String
    var game: String
    var title: String
    var result: String?
    var updated: Date
    var star: Bool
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

    /// Your website account (set by AppState). Games sync when you're signed in.
    @ObservationIgnored weak var account: AccountStore?
    private(set) var otherGames: [OtherGame] = []
    private(set) var syncStatus: SyncStatus = .idle
    /// How long Carvus took on its last move (ms), for "Thought for …".
    private(set) var lastThinkMs: Double?
    enum SyncStatus: Equatable { case idle, syncing, ok(Date), failed(String) }
    @ObservationIgnored private var pendingDeletes: Set<String> = []
    @ObservationIgnored private var uploadTasks: [UUID: Task<Void, Never>] = [:]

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
        if let file = prefs.serverModelFile, let m = serverChessModels.first(where: { $0.file == file }), account?.isSignedIn == true {
            g.settings.server = CarvusServerModel(file: m.file, name: m.name, version: m.version)
            g.engineName = m.name + " (website)"
        } else {
            g.engineName = engineName
        }
        games.insert(g, at: 0)
        touch(0)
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
        games[i].takebacks += 1
        trimParallel(i)
        touch(i)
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
        recompute(i)
        touch(i)
    }

    // MARK: Saved games

    func rename(_ id: UUID, to title: String) {
        guard let i = index(id) else { return }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard games[i].title != t else { return }
        games[i].title = t
        touch(i)
    }

    func toggleStar(_ id: UUID) {
        guard let i = index(id) else { return }
        games[i].star.toggle()
        touch(i)
    }

    func setNotes(_ id: UUID, _ notes: String) {
        guard let i = index(id), games[i].notes != notes else { return }
        games[i].notes = notes
        touch(i)
    }

    func delete(_ id: UUID) {
        if thinkingGameID == id { moveToken += 1; thinkingGameID = nil }
        dropJobs(for: id, from: 0)
        let wasSynced = game(id)?.serverRaw != nil
        games.removeAll { $0.id == id }
        cache[id] = nil
        uploadTasks[id]?.cancel()
        if wasSynced || account?.isSignedIn == true { deleteOnServer([id.uuidString.lowercased()]) }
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

    private func append(_ m: Move, at i: Int, from p: Position, thinkMs: Double? = nil) {
        let ply = games[i].moves.count
        trimParallel(i)
        games[i].times.append(Date().timeIntervalSince1970 * 1000)
        games[i].thinkMs.append(thinkMs)
        while games[i].ratings.count < ply { games[i].ratings.append(nil) }
        games[i].moves.append(m.uci)
        games[i].sans.append(p.san(m))
        games[i].ratings.append(nil)
        touch(i)
        enqueue(games[i].id, ply + 1)
    }

    /// Keeps per-move arrays the same length as the moves.
    private func trimParallel(_ i: Int) {
        let n = games[i].moves.count
        if games[i].times.count > n { games[i].times.removeLast(games[i].times.count - n) }
        if games[i].thinkMs.count > n { games[i].thinkMs.removeLast(games[i].thinkMs.count - n) }
        while games[i].times.count < n { games[i].times.append(games[i].times.last ?? games[i].createdAt.timeIntervalSince1970 * 1000) }
        while games[i].thinkMs.count < n { games[i].thinkMs.append(nil) }
    }

    @discardableResult
    private func checkEnd(_ id: UUID) -> Bool {
        guard let i = index(id), let end = ChessRules.outcome(positions: positions(id)) else { return false }
        games[i].result = end.0
        games[i].reason = end.1
        recompute(i)
        touch(i)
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
        let startFEN = games[i].startFEN, uciMoves = games[i].moves
        let client = account?.client
        Task.detached(priority: .userInitiated) {
            let start = Date()
            var pick: Move?
            var ms: Double?
            var failure: String?
            if let server = settings.server {
                // The website's Carvus plays this move.
                do {
                    let r = try await Self.serverMove(client: client, model: server, settings: settings, startFEN: startFEN, moves: uciMoves)
                    pick = r.0; ms = r.1
                } catch {
                    failure = (error as? SiteError)?.message ?? error.localizedDescription
                }
            } else {
                pick = try? brain.pickMove(history: history, settings: settings).move
                ms = Date().timeIntervalSince(start) * 1000
            }
            // A short, human pause so moves don't snap back instantly.
            let wait = 0.5 + Double.random(in: 0...0.45) - Date().timeIntervalSince(start)
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            await self.carvusPicked(pick, token: token, id: id, count: count, thinkMs: ms, failure: failure)
        }
    }

    /// POST /api/app/games/move. 503 = busy: retried a few times.
    nonisolated private static func serverMove(client: SiteClient?, model: CarvusServerModel, settings: CarvusGameSettings,
                                               startFEN: String, moves: [String]) async throws -> (Move, Double?) {
        guard let client, client.token != nil else { throw SiteError(status: 401, message: "Sign in to play the website's Carvus.") }
        var body: [String: Any] = ["game": "chess", "moves": moves, "model": model.file,
                                   "target": Int((settings.target * 100).rounded()), "temperature": settings.temperature,
                                   "winFromMove": settings.playToWinFrom ?? 0]
        if startFEN != Position.startFEN { body["startFen"] = startFEN }
        for attempt in 0..<4 {
            do {
                let obj = try await client.json("/api/app/games/move", method: "POST", body: body, retry: false)
                guard let mv = obj["move"] as? [String: Any], let uci = mv["uci"] as? String, let m = Move(uci: uci) else {
                    throw SiteError(status: 0, message: "The website's Carvus didn't send a move.")
                }
                return (m, obj["ms"] as? Double)
            } catch let e as SiteError where e.status == 503 && attempt < 3 {
                try await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
        throw SiteError(status: 503, message: "The website is busy. Try again in a few seconds.")
    }

    private func carvusPicked(_ m: Move?, token: Int, id: UUID, count: Int, thinkMs: Double?, failure: String?) {
        guard token == moveToken else { return }
        thinkingGameID = nil
        guard let i = index(id), !games[i].isFinished, games[i].moves.count == count,
              let p = positions(id).last else { return }
        guard let m, p.legalMoves().contains(m) else {
            engineError = failure ?? "Carvus couldn't find a move. Try taking back or starting over."
            return
        }
        lastThinkMs = thinkMs
        append(m, at: i, from: p, thinkMs: thinkMs)
        checkEnd(id)
    }

    /// Retries Carvus's move after an error (e.g. the website was busy).
    func retryCarvus(_ id: UUID) {
        engineError = nil
        resumeIfNeeded(id)
    }

    // MARK: Website library (shared with guythatlives.net)

    /// Chess versions the website can play, from its config.
    var serverChessModels: [SiteGameModel] {
        guard let c = account?.config?.chess, c.ready, c.serverMoves != false else { return [] }
        return c.models ?? []
    }

    /// Marks a game changed and saves it to your account shortly after.
    private func touch(_ i: Int) {
        games[i].updatedAt = Date()
        games[i].needsUpload = true
        scheduleUpload(games[i].id)
    }

    private func scheduleUpload(_ id: UUID) {
        guard account?.isSignedIn == true else { return }
        uploadTasks[id]?.cancel()
        uploadTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            if Task.isCancelled { return }
            await self?.upload(id)
        }
    }

    func syncNow() {
        Task { await sync() }
    }

    /// Pulls the library, adopts newer copies, then saves anything changed here.
    func sync() async {
        guard let account, account.isSignedIn else { otherGames = []; syncStatus = .idle; return }
        guard syncStatus != .syncing else { return }
        syncStatus = .syncing
        let client = account.client
        do {
            if !pendingDeletes.isEmpty {
                let ids = Array(pendingDeletes)
                _ = try await client.json("/api/chess/delete", method: "POST", body: ["ids": ids])
                pendingDeletes.subtract(ids)
                scheduleSave()
            }
            let obj = try await client.json("/api/chess/games")
            let list = obj["games"] as? [[String: Any]] ?? []
            var others: [OtherGame] = []
            var serverChess: Set<UUID> = []
            for s in list {
                guard let sid = s["id"] as? String else { continue }
                let kind = (s["game"] as? String) ?? "chess"
                let updated = (s["updated"] as? Double) ?? 0
                if kind != "chess" {
                    others.append(OtherGame(id: sid, game: kind, title: (s["title"] as? String) ?? "",
                                            result: s["result"] as? String,
                                            updated: Date(timeIntervalSince1970: updated / 1000), star: s["star"] as? Bool ?? false))
                    continue
                }
                guard let uuid = UUID(uuidString: sid) else { continue }
                serverChess.insert(uuid)
                let local = game(uuid)
                let localMs = (local?.updatedAt.timeIntervalSince1970 ?? 0) * 1000
                if local == nil || updated > localMs + 1 {
                    let full = try await client.json("/api/chess/game?id=\(sid)")
                    if let raw = full["game"] as? [String: Any] { adoptServer(raw) }
                }
            }
            // Deleted on another device: drop local copies that were synced before.
            for g in games where g.serverRaw != nil && !serverChess.contains(g.id) && !g.needsUpload {
                games.removeAll { $0.id == g.id }
                cache[g.id] = nil
            }
            otherGames = others.sorted { $0.updated > $1.updated }
            for g in games where g.needsUpload { await upload(g.id) }
            syncStatus = .ok(Date())
        } catch {
            account.handle(error)
            syncStatus = .failed((error as? SiteError)?.message ?? error.localizedDescription)
        }
    }

    private func upload(_ id: UUID) async {
        guard let account, account.isSignedIn, let g = game(id) else { return }
        let dict = serverDict(g)
        do {
            _ = try await account.client.json("/api/chess/save", method: "POST", body: ["game": dict])
            guard let i = index(id), games[i].updatedAt == g.updatedAt else { return }
            games[i].needsUpload = false
            games[i].serverRaw = try? JSONSerialization.data(withJSONObject: dict)
        } catch let e as SiteError where e.status == 409 && (e.body["stale"] as? Bool == true) {
            // The website has a newer copy: use that one.
            if let newer = e.body["game"] as? [String: Any] { adoptServer(newer) }
        } catch let e as SiteError where e.status == 410 {
            games.removeAll { $0.id == id }
            cache[id] = nil
        } catch {
            account.handle(error)
        }
    }

    private func deleteOnServer(_ ids: [String]) {
        pendingDeletes.formUnion(ids)
        scheduleSave()
        guard let account, account.isSignedIn else { return }
        Task {
            do {
                _ = try await account.client.json("/api/chess/delete", method: "POST", body: ["ids": ids])
                pendingDeletes.subtract(ids)
                scheduleSave()
            } catch { account.handle(error) }
        }
    }

    /// Deletes a Dropline / Liar's Dice / … game from your library.
    func deleteOther(_ g: OtherGame) {
        otherGames.removeAll { $0.id == g.id }
        deleteOnServer([g.id])
    }

    /// The website's chess game format (APP_API.md "Saved games"), merged over its last copy so nothing is lost.
    private func serverDict(_ g: ChessGameRecord) -> [String: Any] {
        var d = (g.serverRaw.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let pos = g.positions()
        let ms: (Date) -> Double = { ($0.timeIntervalSince1970 * 1000).rounded() }
        d["id"] = g.id.uuidString.lowercased()
        d["source"] = d["source"] ?? "play"
        if let s = g.settings.server {
            var m: [String: Any] = ["file": s.file, "name": s.name]
            if let v = s.version { m["version"] = v }
            d["model"] = m
        } else if d["model"] == nil {
            d["model"] = ["file": model.source == .imported ? model.fileName : "carvus-v1.onnx", "name": "Carvus (on iPhone)", "version": model.source == .imported ? "imported" : "v1"]
        }
        var settings = d["settings"] as? [String: Any] ?? [:]
        settings["color"] = g.settings.playerColor == .white ? "w" : "b"
        settings["target"] = Int((g.settings.target * 100).rounded())
        settings["winFromMove"] = g.settings.playToWinFrom ?? 0
        settings["judge"] = settings["judge"] ?? "own"
        settings["temperature"] = g.settings.temperature
        d["settings"] = settings
        d["startFen"] = g.startFEN
        d["finalFen"] = pos.last?.fen ?? g.startFEN
        d["moves"] = g.moves
        d["sans"] = g.sans
        d["times"] = g.moves.indices.map { $0 < g.times.count ? g.times[$0] : ms(g.updatedAt) }
        d["thinkMs"] = g.moves.indices.map { i -> Any in (i < g.thinkMs.count ? g.thinkMs[i] : nil).map { $0 as Any } ?? NSNull() }
        d["legal"] = g.moves.indices.map { $0 < pos.count ? pos[$0].legalMoves().count : 0 }
        switch g.result {
        case .whiteWins: d["result"] = "1-0"
        case .blackWins: d["result"] = "0-1"
        case .draw: d["result"] = "1/2-1/2"
        case nil: d["result"] = "*"
        }
        let endings: [EndReason: String] = [.checkmate: "checkmate", .resigned: "resignation", .stalemate: "stalemate",
                                            .repetition: "repetition", .fiftyMove: "fifty", .insufficient: "material"]
        d["ending"] = g.reason.flatMap { endings[$0] } ?? NSNull()
        d["takebacks"] = g.takebacks
        d["created"] = ms(g.createdAt)
        d["updated"] = ms(g.updatedAt)
        d["title"] = g.title
        d["note"] = g.notes
        d["star"] = g.star
        return d
    }

    /// Takes the website's copy of a chess game (newer than ours, or new to this phone).
    private func adoptServer(_ d: [String: Any]) {
        guard let sid = d["id"] as? String, let uuid = UUID(uuidString: sid) else { return }
        var g = game(uuid) ?? ChessGameRecord()
        g.id = uuid
        g.startFEN = d["startFen"] as? String ?? Position.startFEN
        let moves = d["moves"] as? [String] ?? []
        // Rebuild SAN from the moves so it always matches this app's rules.
        var p = Position(fen: g.startFEN) ?? .start
        var ok: [String] = [], sans: [String] = []
        for u in moves {
            guard let m = Move(uci: u), p.legalMoves().contains(m) else { break }
            sans.append(p.san(m)); ok.append(u); p = p.applying(m)
        }
        let changedMoves = ok != g.moves
        g.moves = ok
        g.sans = sans
        let settings = d["settings"] as? [String: Any] ?? [:]
        g.settings.playerColor = (settings["color"] as? String) == "b" ? .black : .white
        if let t = settings["target"] as? Double { g.settings.target = min(1, max(0, t > 1 ? t / 100 : t)) }
        if let w = settings["winFromMove"] as? Int { g.settings.playToWinFrom = w > 0 ? w : nil }
        if let t = settings["temperature"] as? Double { g.settings.temperature = t }
        if let m = d["model"] as? [String: Any], let file = m["file"] as? String, (m["name"] as? String)?.contains("iPhone") != true {
            g.settings.server = CarvusServerModel(file: file, name: m["name"] as? String ?? "Carvus", version: m["version"] as? String)
            g.engineName = (m["name"] as? String ?? "Carvus") + " (website)"
        }
        g.times = (d["times"] as? [Double]) ?? []
        g.thinkMs = ((d["thinkMs"] as? [Any]) ?? []).map { $0 as? Double }
        g.takebacks = d["takebacks"] as? Int ?? 0
        g.title = d["title"] as? String ?? ""
        g.notes = d["note"] as? String ?? ""
        g.star = d["star"] as? Bool ?? false
        switch d["result"] as? String {
        case "1-0": g.result = .whiteWins
        case "0-1": g.result = .blackWins
        case "1/2-1/2": g.result = .draw
        default: g.result = nil
        }
        let endings: [String: EndReason] = ["checkmate": .checkmate, "resignation": .resigned, "stalemate": .stalemate,
                                            "repetition": .repetition, "fifty": .fiftyMove, "material": .insufficient]
        g.reason = g.result == nil ? nil : (d["ending"] as? String).flatMap { endings[$0] } ?? (g.result == .draw ? .stalemate : .resigned)
        if let c = d["created"] as? Double { g.createdAt = Date(timeIntervalSince1970: c / 1000) }
        if let u = d["updated"] as? Double { g.updatedAt = Date(timeIntervalSince1970: u / 1000) }
        if changedMoves { g.posEvals = []; g.ratings = Array(repeating: nil, count: ok.count) }
        g.needsUpload = false
        g.serverRaw = try? JSONSerialization.data(withJSONObject: d)
        if let i = index(uuid) {
            games[i] = g
        } else {
            games.append(g)
            games.sort { $0.updatedAt > $1.updatedAt }
        }
        cache[uuid] = nil
        if let i = index(uuid) { recompute(i) }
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
        if let b = CarvusModelFiles.bundledURL { tries.append((b, .bundled, "carvus-v1.onnx")) }
        var lastError: String?
        for (url, source, fileName) in tries {
            do {
                let e = try CarvusONNXEvaluator(modelURL: url, name: source == .bundled ? "Carvus v1" : "Carvus (\(fileName))")
                brain = CarvusBrain(evaluator: e)
                let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
                model = CarvusModelInfo(source: source, fileName: fileName, sizeBytes: size, check: nil, error: lastError)
                runSelfTest(e, strict: source == .bundled)
                return
            } catch {
                lastError = "\(fileName) didn't load: \(error.localizedDescription)"
            }
        }
        brain = CarvusBrain(evaluator: ClassicEvaluator())
        model = CarvusModelInfo(source: .none, fileName: "", sizeBytes: 0, check: nil, error: lastError)
    }

    private func runSelfTest(_ e: PositionEvaluator, strict: Bool) {
        Task.detached(priority: .utility) {
            let result = CarvusModelFiles.selfTest(e, strict: strict)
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
            if case .failed(let why) = CarvusModelFiles.selfTest(e, strict: false) { throw NSError(domain: "Carvus", code: 1, userInfo: [NSLocalizedDescriptionKey: why]) }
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

    private struct Saved: Codable { var games: [ChessGameRecord]; var pendingDeletes: [String]? }

    private func load() {
        guard let data = try? Data(contentsOf: Self.fileURL),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        games = saved.games
        pendingDeletes = Set(saved.pendingDeletes ?? [])
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = Saved(games: games, pendingDeletes: Array(pendingDeletes))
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
