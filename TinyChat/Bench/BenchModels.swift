import Foundation

// A benchmark is a list of cases. Each case is a scripted chat (the last line is from the user),
// and the model's reply is scored by plain text checks, the same way the website's TinyBench does it
// (lib/bench-suite.js). No judge model, so scores are comparable across versions.

enum CheckType: String, Codable, CaseIterable, Identifiable, Sendable {
    case contains, notContains, exact, startsWith, wordCount, sentenceCount, numberedItems, noUppercase, repetition, endsPunct, json

    var id: String { rawValue }

    var title: String {
        switch self {
        case .contains: return "Mentions"
        case .notContains: return "Doesn't mention"
        case .exact: return "Whole reply matches"
        case .startsWith: return "Starts with"
        case .wordCount: return "Word count"
        case .sentenceCount: return "Sentence count"
        case .numberedItems: return "Numbered list items"
        case .noUppercase: return "No capital letters"
        case .repetition: return "Doesn't loop"
        case .endsPunct: return "Ends with a full sentence"
        case .json: return "Valid JSON with keys"
        }
    }

    var icon: String {
        switch self {
        case .contains: return "text.magnifyingglass"
        case .notContains: return "nosign"
        case .exact: return "equal.circle"
        case .startsWith: return "arrow.right.to.line"
        case .wordCount: return "textformat.123"
        case .sentenceCount: return "text.alignleft"
        case .numberedItems: return "list.number"
        case .noUppercase: return "textformat.size.smaller"
        case .repetition: return "repeat"
        case .endsPunct: return "period"
        case .json: return "curlybraces"
        }
    }

    var help: String {
        switch self {
        case .contains: return "Passes if the reply matches any of these patterns. One per line. Patterns are regular expressions, so \\b means a word edge (\\bparis\\b)."
        case .notContains: return "Passes if the reply matches none of these patterns. Good for catching the common wrong answer."
        case .exact: return "Passes if the whole reply (quotes trimmed) matches this regular expression, like ^YES[.!]?$"
        case .startsWith: return "Passes if the reply begins with this exact text (case ignored)."
        case .wordCount: return "Counts words, ignoring list markers and punctuation."
        case .sentenceCount: return "Counts sentences split on . ! and ?"
        case .numberedItems: return "Counts lines that start with 1. or 1) style numbers."
        case .noUppercase: return "Passes if there isn't a single capital letter."
        case .repetition: return "Share of distinct three-word phrases. Normal writing is near 100%, a model stuck in a loop drops low."
        case .endsPunct: return "Passes if the reply ends in . ! or ? (not cut off mid-sentence)."
        case .json: return "Finds the {...} in the reply, checks it parses, and that it has these keys."
        }
    }

    var usesPatterns: Bool { self == .contains || self == .notContains }
    var usesPattern: Bool { self == .exact }
    var usesText: Bool { self == .startsWith }
    var usesRange: Bool { self == .wordCount || self == .sentenceCount || self == .numberedItems }
    var usesRatio: Bool { self == .repetition }
    var usesKeys: Bool { self == .json }
    var usesCase: Bool { usesPatterns || usesPattern }
}

struct BenchCheck: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var type: CheckType
    var label: String = ""
    var patterns: [String] = []
    var text: String = ""
    var min: Int?
    var max: Int?
    var ratio: Double = 0.7
    var keys: [String] = []
    var caseSensitive = false

    var displayLabel: String { label.isEmpty ? autoLabel : label }

    var autoLabel: String {
        switch type {
        case .contains: return "Mentions \(patterns.first.map(Self.plain) ?? "…")"
        case .notContains: return "Doesn't mention \(patterns.first.map(Self.plain) ?? "…")"
        case .exact: return "Reply is exactly \(Self.plain(text.isEmpty ? patterns.first ?? "" : text))"
        case .startsWith: return "Starts with \"\(text)\""
        case .wordCount: return "\(Self.rangeText(min, max)) words"
        case .sentenceCount: return "\(Self.rangeText(min, max)) sentences"
        case .numberedItems: return "\(Self.rangeText(min, max)) numbered items"
        case .noUppercase: return "No capital letters"
        case .repetition: return "Doesn't loop (≥ \(Int(ratio * 100))% distinct)"
        case .endsPunct: return "Ends with a finished sentence"
        case .json: return "JSON with \(keys.joined(separator: ", "))"
        }
    }

    static func plain(_ pattern: String) -> String {
        pattern.replacingOccurrences(of: "\\b", with: "").replacingOccurrences(of: "^", with: "")
            .replacingOccurrences(of: "$", with: "")
    }

    static func rangeText(_ min: Int?, _ max: Int?) -> String {
        switch (min, max) {
        case let (a?, b?) where a == b: return "\(a)"
        case let (a?, b?): return "\(a)–\(b)"
        case let (nil, b?): return "≤ \(b)"
        case let (a?, nil): return "≥ \(a)"
        default: return "any"
        }
    }
}

struct BenchCase: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var category: String
    var turns: [ChatTurn]
    var maxTokens: Int = 128
    /// Earn the share of checks that pass, instead of all-or-nothing.
    var partial = false
    var checks: [BenchCheck]

    var prompt: String { turns.last(where: { $0.role == .user })?.text ?? "" }
    var isValid: Bool { turns.last?.role == .user && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !checks.isEmpty }
}

struct Benchmark: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var blurb: String = ""
    var icon: String = "gauge.with.dots.needle.33percent"
    /// Built-in presets are read-only (duplicate to edit).
    var isPreset = false
    var cases: [BenchCase] = []
    var updatedAt = Date()

    var categories: [String] {
        var seen: [String] = []
        for c in cases where !seen.contains(c.category) { seen.append(c.category) }
        return seen
    }
}

/// Which model a run talks to.
enum ModelTarget: Codable, Hashable, Sendable {
    case local(String)   // LocalModel.id
    case online(String)  // website model id

    var isOnline: Bool { if case .online = self { return true }; return false }
}

struct CheckOutcome: Codable, Hashable, Sendable {
    var label: String
    var pass: Bool
    var detail: String
}

struct CaseResult: Codable, Identifiable, Hashable, Sendable {
    var id: UUID { caseID }
    var caseID: UUID
    var name: String
    var category: String
    var prompt: String
    var reply: String
    var score: Double
    var pass: Bool
    var checks: [CheckOutcome]
    var seconds: Double
    var error: String?
}

struct BenchRun: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var benchmarkID: UUID
    var benchmarkName: String
    var modelName: String
    var target: ModelTarget
    var temperature: Double
    var date = Date()
    var results: [CaseResult] = []
    var finished = false

    var scored: [CaseResult] { results.filter { $0.error == nil } }

    /// 0–100, mean over categories (like the site), so one big category can't swamp the rest.
    var overall: Double? {
        let cats = categoryScores.compactMap(\.score)
        guard !cats.isEmpty else { return nil }
        return cats.reduce(0, +) / Double(cats.count)
    }

    struct CategoryScore: Hashable { var name: String; var score: Double?; var passed: Int; var total: Int }

    var categoryScores: [CategoryScore] {
        var order: [String] = []
        for r in results where !order.contains(r.category) { order.append(r.category) }
        return order.map { cat in
            let list = results.filter { $0.category == cat }
            let ok = list.filter { $0.error == nil }
            let score = ok.isEmpty ? nil : ok.map(\.score).reduce(0, +) / Double(ok.count) * 100
            return CategoryScore(name: cat, score: score, passed: ok.filter(\.pass).count, total: list.count)
        }
    }

    var totalSeconds: Double { results.map(\.seconds).reduce(0, +) }
}

// MARK: - Scoring (port of runCheck / scoreReply)

enum BenchScorer {
    static func score(_ c: BenchCase, reply: String) -> (score: Double, pass: Bool, checks: [CheckOutcome]) {
        let outs = c.checks.map { check -> CheckOutcome in
            let (pass, detail) = run(check, on: reply)
            return CheckOutcome(label: check.displayLabel, pass: pass, detail: detail)
        }
        let passed = outs.filter(\.pass).count
        let all = passed == outs.count && !outs.isEmpty
        let score = c.partial ? (outs.isEmpty ? 0 : Double(passed) / Double(outs.count)) : (all ? 1 : 0)
        return (score, all, outs)
    }

    static func run(_ check: BenchCheck, on reply: String) -> (Bool, String) {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        switch check.type {
        case .contains:
            let hit = check.patterns.first { matches($0, text, check.caseSensitive) }
            return (hit != nil, hit != nil ? "found" : "not found")
        case .notContains:
            let hit = check.patterns.first { matches($0, text, check.caseSensitive) }
            return (hit == nil, hit != nil ? "found \(BenchCheck.plain(hit!))" : "absent")
        case .exact:
            let pattern = check.text.isEmpty ? (check.patterns.first ?? "") : check.text
            let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`")).trimmingCharacters(in: .whitespacesAndNewlines)
            let ok = matches(pattern, trimmed, check.caseSensitive)
            return (ok, ok ? "matches" : "doesn't match")
        case .startsWith:
            let head = String(text.drop { "\"'`*".contains($0) })
            let ok = head.lowercased().hasPrefix(check.text.lowercased())
            return (ok, ok ? "matches" : "starts \"\(head.prefix(check.text.count + 8))\"")
        case .wordCount:
            let n = words(text).count
            return (inRange(n, check), "\(n) words (want \(BenchCheck.rangeText(check.min, check.max)))")
        case .sentenceCount:
            let n = sentences(text).count
            return (inRange(n, check), "\(n) sentences (want \(BenchCheck.rangeText(check.min, check.max)))")
        case .numberedItems:
            let n = text.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { matches(#"^\s*\d+[.)]\s+\S"#, String($0), true) }.count
            return (inRange(n, check), "\(n) numbered items (want \(BenchCheck.rangeText(check.min, check.max)))")
        case .noUppercase:
            let caps = text.unicodeScalars.filter { CharacterSet.uppercaseLetters.contains($0) }.count
            return (caps == 0, caps == 0 ? "none" : "\(caps) capital letters")
        case .repetition:
            let r = distinctTrigrams(text)
            return (r >= check.ratio, "\(Int((r * 100).rounded()))% distinct (want ≥ \(Int(check.ratio * 100))%)")
        case .endsPunct:
            let ok = matches(#"[.!?]["'”’)]*$"#, text, true)
            return (ok, ok ? "yes" : "cut off or unpunctuated")
        case .json:
            guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
                  let data = String(text[start...end]).data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return (false, "no JSON object")
            }
            let missing = check.keys.filter { obj[$0] == nil }
            return (missing.isEmpty, missing.isEmpty ? "valid" : "missing \(missing.joined(separator: ", "))")
        }
    }

    private static func inRange(_ n: Int, _ c: BenchCheck) -> Bool {
        (c.min.map { n >= $0 } ?? true) && (c.max.map { n <= $0 } ?? true)
    }

    static func matches(_ pattern: String, _ text: String, _ caseSensitive: Bool) -> Bool {
        guard !pattern.isEmpty else { return false }
        let opts: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        guard let re = try? NSRegularExpression(pattern: pattern, options: opts) else {
            // Not a valid regex: fall back to a plain substring test.
            return caseSensitive ? text.contains(pattern) : text.lowercased().contains(pattern.lowercased())
        }
        return re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func isValidPattern(_ pattern: String) -> Bool {
        (try? NSRegularExpression(pattern: pattern)) != nil
    }

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map { w in
            String(w).trimmingCharacters(in: CharacterSet.letters.union(.decimalDigits).inverted)
        }.filter { !$0.isEmpty }
    }

    static func sentences(_ text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"(?<=[.!?])["'”’)]*\s+"#) else { return [text] }
        let ns = text as NSString
        var parts: [String] = []
        var last = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            parts.append(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
            last = m.range.location + m.range.length
        }
        parts.append(ns.substring(from: last))
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.rangeOfCharacter(from: CharacterSet.letters.union(.decimalDigits)) != nil }
    }

    static func distinctTrigrams(_ text: String) -> Double {
        let w = words(text.lowercased())
        guard w.count >= 6 else { return 1 }
        var grams: [String] = []
        for i in 0..<(w.count - 2) { grams.append("\(w[i]) \(w[i + 1]) \(w[i + 2])") }
        return Double(Set(grams).count) / Double(grams.count)
    }
}
