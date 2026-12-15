import Foundation
import Observation
import UIKit

/// Your benchmarks, past runs, and the run in progress.
@MainActor
@Observable
final class BenchStore {
    var custom: [Benchmark] = [] { didSet { scheduleSave() } }
    private(set) var runs: [BenchRun] = [] { didSet { scheduleSave() } }

    /// 0.0–0.2. Low on purpose: benchmarks should measure the model, not the dice.
    var temperature: Double = 0.0 { didSet { savePrefs() } }
    var target: ModelTarget? { didSet { savePrefs() } }

    struct LiveRun: Equatable {
        var run: BenchRun
        var total: Int
        var index: Int = 0
        var currentName: String = ""
        var reply: String = ""
        var cancelled = false
    }

    private(set) var live: LiveRun?
    var isRunning: Bool { live.map { !$0.run.finished && !$0.cancelled } ?? false }

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init() {
        load()
        loadPrefs()
    }

    // MARK: Library

    var all: [Benchmark] { BenchPresets.all + custom }

    func benchmark(id: UUID) -> Benchmark? { all.first { $0.id == id } }

    func runs(for id: UUID) -> [BenchRun] { runs.filter { $0.benchmarkID == id } }

    func lastRun(for id: UUID) -> BenchRun? { runs.first { $0.benchmarkID == id && $0.finished } }

    /// A fresh, editable copy (new ids so it never collides with the original).
    func duplicate(_ b: Benchmark) -> Benchmark {
        var copy = b
        copy.id = UUID()
        copy.isPreset = false
        copy.name = uniqueName(b.name + " copy")
        copy.updatedAt = Date()
        copy.cases = b.cases.map { c in
            var c = c
            c.id = UUID()
            c.checks = c.checks.map { var k = $0; k.id = UUID(); return k }
            return c
        }
        return copy
    }

    func blank() -> Benchmark {
        Benchmark(name: uniqueName("My benchmark"), blurb: "", icon: "slider.horizontal.3", cases: [
            BenchCase(name: "First case", category: "General", turns: [.user("")], checks: [.contains([], "")])
        ])
    }

    func save(_ b: Benchmark) {
        var b = b
        b.isPreset = false
        b.updatedAt = Date()
        if let i = custom.firstIndex(where: { $0.id == b.id }) { custom[i] = b } else { custom.insert(b, at: 0) }
    }

    func delete(_ b: Benchmark) {
        custom.removeAll { $0.id == b.id }
        runs.removeAll { $0.benchmarkID == b.id }
    }

    func deleteRun(_ r: BenchRun) { runs.removeAll { $0.id == r.id } }

    private func uniqueName(_ base: String) -> String {
        let names = Set(all.map(\.name))
        if !names.contains(base) { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    // MARK: Running

    func settings(for c: BenchCase) -> GenerationSettings {
        GenerationSettings(temperature: temperature, topK: 40, topP: 0.95, repeatPenalty: 1.1,
                           maxReplyTokens: c.maxTokens, systemPrompt: "")
    }

    func start(_ b: Benchmark, target: ModelTarget, modelName: String, models: ModelStore, remote: RemoteConfig) {
        guard !isRunning else { return }
        let cases = b.cases.filter(\.isValid)
        guard !cases.isEmpty else { return }
        let run = BenchRun(benchmarkID: b.id, benchmarkName: b.name, modelName: modelName, target: target, temperature: temperature)
        live = LiveRun(run: run, total: cases.count)
        UIApplication.shared.isIdleTimerDisabled = true

        task = Task { [weak self] in
            guard let self else { return }
            for (i, c) in cases.enumerated() {
                if Task.isCancelled { break }
                self.live?.index = i
                self.live?.currentName = c.name
                self.live?.reply = ""
                let result = await self.runCase(c, target: target, models: models, remote: remote, live: true)
                if Task.isCancelled { break }
                self.live?.run.results.append(result)
            }
            self.finish()
        }
    }

    func cancel() {
        task?.cancel()
        LlamaRunner.shared.cancel()
        live?.cancelled = true
        finish()
    }

    /// Closes the finished run sheet.
    func dismissLive() {
        if !isRunning { live = nil }
    }

    private func finish() {
        guard var l = live, !l.run.finished else { return }
        UIApplication.shared.isIdleTimerDisabled = false
        task = nil
        l.run.finished = !l.cancelled
        if !l.run.results.isEmpty {
            runs.insert(l.run, at: 0)
            if runs.count > 300 { runs.removeLast(runs.count - 300) }
        }
        l.run.finished = true
        live = l
    }

    /// Runs one case. Used by full runs and by "Try it" in the editor.
    func runCase(_ c: BenchCase, target: ModelTarget, models: ModelStore, remote: RemoteConfig, live: Bool = false) async -> CaseResult {
        let t0 = Date()
        var reply = ""
        var failure: String?
        do {
            let stream = try await Backend.stream(target: target, turns: c.turns, settings: settings(for: c), models: models, remote: remote)
            var lastFlush = Date.distantPast
            for try await piece in stream {
                reply += piece
                if live, Date().timeIntervalSince(lastFlush) > 0.05 {
                    lastFlush = Date()
                    self.live?.reply = reply
                }
            }
            if live { self.live?.reply = reply }
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
        let secs = Date().timeIntervalSince(t0)
        let scored = BenchScorer.score(c, reply: reply)
        return CaseResult(caseID: c.id, name: c.name, category: c.category, prompt: c.prompt,
                          reply: reply.trimmingCharacters(in: .whitespacesAndNewlines),
                          score: failure == nil ? scored.score : 0, pass: failure == nil && scored.pass,
                          checks: scored.checks, seconds: secs, error: failure)
    }

    // MARK: Persistence

    private struct Saved: Codable { var custom: [Benchmark]; var runs: [BenchRun] }

    nonisolated private static let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("benchmarks.json")
    }()

    private func load() {
        guard let data = try? Data(contentsOf: Self.fileURL),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        custom = saved.custom
        runs = saved.runs
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = Saved(custom: custom, runs: runs)
        let url = Self.fileURL
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
    }

    private struct Prefs: Codable { var temperature: Double; var target: ModelTarget? }
    @ObservationIgnored private var loadingPrefs = false

    private func loadPrefs() {
        loadingPrefs = true
        defer { loadingPrefs = false }
        guard let data = UserDefaults.standard.data(forKey: "bench.prefs.v1"),
              let p = try? JSONDecoder().decode(Prefs.self, from: data) else { return }
        temperature = min(0.2, max(0, p.temperature))
        target = p.target
    }

    private func savePrefs() {
        guard !loadingPrefs else { return }
        if let data = try? JSONEncoder().encode(Prefs(temperature: temperature, target: target)) {
            UserDefaults.standard.set(data, forKey: "bench.prefs.v1")
        }
    }
}
