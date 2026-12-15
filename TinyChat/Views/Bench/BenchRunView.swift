import SwiftUI

/// Live view of a run in progress; turns into the results once it's done.
struct BenchRunView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let live = state.bench.live {
                    if state.bench.isRunning {
                        running(live)
                    } else {
                        BenchResultsContent(run: live.run)
                    }
                } else {
                    ContentUnavailableView("No run", systemImage: "gauge.with.dots.needle.0percent")
                }
            }
            .background(Backdrop(intensity: 0.8))
            .navigationTitle(state.bench.isRunning ? "Running" : "Results")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(state.bench.isRunning ? "Hide" : "Done") {
                        state.bench.dismissLive()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private func running(_ live: BenchStore.LiveRun) -> some View {
        let done = live.run.results.count
        let fraction = Double(done) / Double(max(1, live.total))
        return ScrollView {
            VStack(spacing: 20) {
                ZStack {
                    Circle().stroke(Theme.line.opacity(0.6), lineWidth: 10)
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(Theme.userBubble, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.snappy, value: fraction)
                    VStack(spacing: 2) {
                        Text("\(done)/\(live.total)")
                            .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(Theme.ink)
                        Text("cases").font(.caption).foregroundStyle(Theme.inkSoft)
                    }
                }
                .frame(width: 140, height: 140)
                .padding(.top, 8)

                VStack(spacing: 4) {
                    Text(live.run.benchmarkName).font(Theme.wordmark(20)).foregroundStyle(Theme.ink)
                    Text("\(live.run.modelName) · temp \(String(format: "%.2f", live.run.temperature))")
                        .font(.caption).foregroundStyle(Theme.inkSoft)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Label(live.currentName.isEmpty ? "Starting…" : live.currentName, systemImage: "text.bubble")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.inkSoft)
                    Group {
                        if live.reply.isEmpty {
                            TypingDots()
                        } else {
                            Text(live.reply + " ▍")
                                .font(.subheadline)
                                .foregroundStyle(Theme.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(minHeight: 60, alignment: .topLeading)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard(cornerRadius: 22)

                if !live.run.results.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(live.run.results.reversed()) { r in
                            HStack(spacing: 10) {
                                ResultIcon(result: r)
                                Text(r.name).font(.subheadline).foregroundStyle(Theme.ink).lineLimit(1)
                                Spacer()
                                Text(String(format: "%.1fs", r.seconds)).font(.caption.monospacedDigit()).foregroundStyle(Theme.inkSoft)
                            }
                        }
                    }
                    .padding(16)
                    .glassCard(cornerRadius: 22)
                }

                Button(role: .destructive) {
                    state.bench.cancel()
                } label: {
                    WideLabel(title: "Stop run", systemImage: "stop.fill")
                }
                .secondaryAction()

                Text("Keep TinyChat open while it runs. iPhones pause the model in the background.")
                    .font(.caption)
                    .foregroundStyle(Theme.inkSoft)
                    .multilineTextAlignment(.center)
            }
            .padding(16)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
    }
}

struct ResultIcon: View {
    let result: CaseResult
    var body: some View {
        Group {
            if result.error != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
            } else if result.pass {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.moss)
            } else if result.score > 0 {
                Image(systemName: "circle.lefthalf.filled").foregroundStyle(Color(light: 0xC98A1B, dark: 0xE8B44F))
            } else {
                Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.warn)
            }
        }
        .font(.body)
        .accessibilityLabel(result.error != nil ? "Error" : result.pass ? "Pass" : result.score > 0 ? "Partial" : "Fail")
    }
}

/// Results of a past run, pushed from a benchmark's page.
struct BenchResultsView: View {
    let run: BenchRun
    var body: some View {
        BenchResultsContent(run: run)
            .background(Backdrop(intensity: 0.7))
            .navigationTitle("Results")
            .navigationBarTitleDisplayMode(.inline)
    }
}

struct BenchResultsContent: View {
    let run: BenchRun
    @State private var filter: Filter = .all
    @State private var expanded: Set<UUID> = []

    enum Filter: String, CaseIterable, Identifiable { case all = "All", failed = "Missed", passed = "Passed"; var id: String { rawValue } }

    private var shown: [CaseResult] {
        switch filter {
        case .all: return run.results
        case .failed: return run.results.filter { !$0.pass }
        case .passed: return run.results.filter(\.pass)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                // Score
                VStack(spacing: 14) {
                    let score = run.overall ?? 0
                    ZStack {
                        Circle().stroke(Theme.line.opacity(0.6), lineWidth: 12)
                        Circle()
                            .trim(from: 0, to: min(1, score / 100))
                            .stroke(ScoreColor.of(score), style: StrokeStyle(lineWidth: 12, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: 0) {
                            Text(run.overall.map { "\(Int($0.rounded()))" } ?? "–")
                                .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(Theme.ink)
                            Text("score").font(.caption).foregroundStyle(Theme.inkSoft)
                        }
                    }
                    .frame(width: 150, height: 150)

                    VStack(spacing: 3) {
                        Text(run.benchmarkName).font(Theme.wordmark(20)).foregroundStyle(Theme.ink)
                        Text("\(run.modelName) · temp \(String(format: "%.2f", run.temperature))")
                            .font(.subheadline).foregroundStyle(Theme.inkSoft)
                        Text("\(run.scored.filter(\.pass).count) of \(run.results.count) passed · \(formatDuration(run.totalSeconds))\(run.finished ? "" : " · stopped early")")
                            .font(.caption).foregroundStyle(Theme.inkSoft)
                    }

                    ShareLink(item: summary) {
                        Label("Share results", systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .glassCapsule()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.ember)
                }
                .padding(20)
                .frame(maxWidth: .infinity)
                .glassCard(cornerRadius: 28)

                // Categories
                VStack(alignment: .leading, spacing: 14) {
                    Label("By category", systemImage: "square.grid.2x2")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.inkSoft)
                    ForEach(run.categoryScores, id: \.name) { cat in
                        ScoreBarRow(title: cat.name, subtitle: "\(cat.passed)/\(cat.total) passed", score: cat.score ?? 0)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard(cornerRadius: 22)

                // Cases
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Show", selection: $filter) {
                        ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    if shown.isEmpty {
                        Text(filter == .failed ? "Nothing missed. Nice." : "Nothing here.")
                            .font(.subheadline).foregroundStyle(Theme.inkSoft)
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                    ForEach(shown) { r in
                        caseRow(r)
                        if r.id != shown.last?.id { Divider() }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard(cornerRadius: 22)
            }
            .padding(16)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
    }

    private func caseRow(_ r: CaseResult) -> some View {
        let open = expanded.contains(r.id)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.snappy) {
                    if open { expanded.remove(r.id) } else { expanded.insert(r.id) }
                }
            } label: {
                HStack(spacing: 10) {
                    ResultIcon(result: r)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.name).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                        Text(r.category).font(.caption2).foregroundStyle(Theme.inkSoft)
                    }
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.inkSoft)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if open {
                VStack(alignment: .leading, spacing: 8) {
                    Text(r.prompt)
                        .font(.caption)
                        .foregroundStyle(Theme.inkSoft)
                        .lineLimit(4)
                    Text(r.error ?? (r.reply.isEmpty ? "(no reply)" : r.reply))
                        .font(.subheadline)
                        .foregroundStyle(r.error == nil ? Theme.ink : Theme.warn)
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.sunk.opacity(0.6)))
                    ForEach(Array(r.checks.enumerated()), id: \.offset) { CheckOutcomeRow(outcome: $0.element) }
                }
                .transition(.opacity)
            }
        }
    }

    private var summary: String {
        var lines = ["\(run.benchmarkName) on \(run.modelName) (temp \(String(format: "%.2f", run.temperature)))",
                     "Score: \(run.overall.map { String(format: "%.1f", $0) } ?? "–")", ""]
        for c in run.categoryScores {
            lines.append("\(c.name): \(c.score.map { String(format: "%.1f", $0) } ?? "–") (\(c.passed)/\(c.total))")
        }
        lines.append("")
        for r in run.results {
            lines.append("\(r.pass ? "PASS" : r.error != nil ? "ERR " : "FAIL") \(r.name): \(r.reply.replacingOccurrences(of: "\n", with: " ").prefix(120))")
        }
        lines.append("\nRun with TinyChat for iPhone")
        return lines.joined(separator: "\n")
    }

    private func formatDuration(_ s: Double) -> String {
        s < 60 ? String(format: "%.0fs", s) : "\(Int(s) / 60)m \(Int(s) % 60)s"
    }
}
