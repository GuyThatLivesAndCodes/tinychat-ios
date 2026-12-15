import SwiftUI

struct BenchDetailView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let benchmarkID: UUID
    var onEdit: (Benchmark) -> Void
    var onRun: () -> Void

    @State private var confirmDelete = false

    var body: some View {
        if let b = state.bench.benchmark(id: benchmarkID) {
            content(b)
        } else {
            ContentUnavailableView("Benchmark deleted", systemImage: "trash")
        }
    }

    private func content(_ b: Benchmark) -> some View {
        let runs = state.bench.runs(for: b.id)
        let target = state.resolvedBenchTarget
        let blocked = state.bench.isRunning || state.isGenerating || target == nil || b.cases.filter(\.isValid).isEmpty

        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 14) {
                        Image(systemName: b.icon)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Theme.userBubble))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(b.name).font(Theme.wordmark(24)).foregroundStyle(Theme.ink)
                            Text("\(b.cases.count) cases · \(b.categories.count) categor\(b.categories.count == 1 ? "y" : "ies")")
                                .font(.caption).foregroundStyle(Theme.inkSoft)
                        }
                    }
                    if !b.blurb.isEmpty {
                        Text(b.blurb).font(.subheadline).foregroundStyle(Theme.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button {
                        guard let target else { return }
                        state.bench.start(b, target: target, modelName: state.name(for: target),
                                          models: state.models, remote: state.remote)
                        onRun()
                    } label: {
                        WideLabel(title: target.map { "Run on \(state.name(for: $0))" } ?? "Pick a model first", systemImage: "play.fill")
                    }
                    .primaryAction()
                    .disabled(blocked)

                    if state.bench.isRunning {
                        Text("Another run is going. Watch it from the Benchmark tab.")
                            .font(.caption).foregroundStyle(Theme.inkSoft)
                    } else if state.isGenerating {
                        Text("TinyChat is still replying in Chat. Run once it's done.")
                            .font(.caption).foregroundStyle(Theme.inkSoft)
                    }

                    HStack(spacing: 10) {
                        Button { onEdit(state.bench.duplicate(b)) } label: {
                            WideLabel(title: "Duplicate", systemImage: "plus.square.on.square")
                        }
                        .secondaryAction()
                        if !b.isPreset {
                            Button { onEdit(b) } label: { WideLabel(title: "Edit", systemImage: "pencil") }
                                .secondaryAction()
                        }
                    }
                }
                .padding(18)
                .glassCard(cornerRadius: 26)

                // Leaderboard
                if !runs.isEmpty {
                    card(title: "Best by model", icon: "trophy") {
                        let best = bestByModel(runs)
                        ForEach(Array(best.enumerated()), id: \.element.id) { i, run in
                            NavigationLink { BenchResultsView(run: run) } label: {
                                ScoreBarRow(rank: i + 1, title: run.modelName,
                                            subtitle: "temp \(String(format: "%.2f", run.temperature)) · \(run.date.formatted(.relative(presentation: .named)))",
                                            score: run.overall ?? 0)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    card(title: "All runs", icon: "clock") {
                        ForEach(runs.prefix(20)) { run in
                            NavigationLink { BenchResultsView(run: run) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(run.modelName).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                                        Text("\(run.date.formatted(date: .abbreviated, time: .shortened)) · temp \(String(format: "%.2f", run.temperature))\(run.finished ? "" : " · stopped early")")
                                            .font(.caption).foregroundStyle(Theme.inkSoft)
                                    }
                                    Spacer()
                                    if let s = run.overall { ScoreBadge(score: s) }
                                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.inkSoft)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Delete run", systemImage: "trash", role: .destructive) { state.bench.deleteRun(run) }
                            }
                            if run.id != runs.prefix(20).last?.id { Divider() }
                        }
                    }
                }

                // Cases
                ForEach(b.categories, id: \.self) { cat in
                    card(title: cat, icon: "list.bullet.rectangle") {
                        let list = b.cases.filter { $0.category == cat }
                        ForEach(list) { c in
                            NavigationLink { CasePreviewView(benchCase: c) } label: {
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(c.name).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                                        Text(c.prompt).font(.caption).foregroundStyle(Theme.inkSoft).lineLimit(2)
                                    }
                                    Spacer()
                                    Text("\(c.checks.count) check\(c.checks.count == 1 ? "" : "s")")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(Theme.inkSoft)
                                        .padding(.horizontal, 8).padding(.vertical, 3)
                                        .background(Capsule().fill(Theme.sunk.opacity(0.7)))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if c.id != list.last?.id { Divider() }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .background(Backdrop(intensity: 0.7))
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !b.isPreset {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Edit", systemImage: "pencil") { onEdit(b) }
                        Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel("More")
                }
            }
        }
        .confirmationDialog("Delete \(b.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete benchmark and its runs", role: .destructive) {
                state.bench.delete(b)
                dismiss()
            }
        }
    }

    private func bestByModel(_ runs: [BenchRun]) -> [BenchRun] {
        var best: [String: BenchRun] = [:]
        for r in runs where r.finished {
            if (r.overall ?? -1) > (best[r.modelName]?.overall ?? -1) { best[r.modelName] = r }
        }
        return best.values.sorted { ($0.overall ?? 0) > ($1.overall ?? 0) }
    }

    private func card<C: View>(title: String, icon: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.inkSoft)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 22)
    }
}

struct ScoreBarRow: View {
    var rank: Int?
    let title: String
    var subtitle: String?
    let score: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                if let rank {
                    Text("\(rank)").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(Theme.inkSoft)
                        .frame(width: 16, alignment: .leading)
                }
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer()
                Text("\(Int(score.rounded()))")
                    .font(.system(.subheadline, design: .rounded).weight(.bold).monospacedDigit())
                    .foregroundStyle(ScoreColor.of(score))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.line.opacity(0.6))
                    Capsule().fill(ScoreColor.of(score))
                        .frame(width: max(6, geo.size.width * min(1, max(0, score / 100))))
                }
            }
            .frame(height: 6)
            if let subtitle {
                Text(subtitle).font(.caption2).foregroundStyle(Theme.inkSoft)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Read-only look at one case: the scripted chat and what gets checked.
struct CasePreviewView: View {
    @Environment(AppState.self) private var state
    let benchCase: BenchCase

    var body: some View {
        List {
            Section("Conversation") {
                ForEach(Array(benchCase.turns.enumerated()), id: \.offset) { _, t in
                    TurnBubble(turn: t)
                }
            }
            Section {
                ForEach(benchCase.checks) { k in
                    Label(k.displayLabel, systemImage: k.type.icon)
                        .font(.subheadline)
                }
            } header: {
                Text("Checks")
            } footer: {
                Text(benchCase.partial ? "Partial credit: earns the share of checks that pass." : "All checks must pass to score.")
            }
            TryCaseSection(benchCase: benchCase)
        }
        .scrollContentBackground(.hidden)
        .background(Backdrop(intensity: 0.5))
        .navigationTitle(benchCase.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct TurnBubble: View {
    let turn: ChatTurn
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(turn.role == .user ? "You" : turn.role == .assistant ? "TinyChat" : "System")
                .font(.caption.weight(.semibold))
                .foregroundStyle(turn.role == .user ? Theme.ember : Theme.inkSoft)
                .frame(width: 62, alignment: .leading)
            Text(turn.text.isEmpty ? "(empty)" : turn.text)
                .font(.subheadline)
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Runs a single case on the chosen bench model and shows how it scored.
struct TryCaseSection: View {
    @Environment(AppState.self) private var state
    let benchCase: BenchCase
    var onReply: ((String) -> Void)?
    @State private var result: CaseResult?
    @State private var trying = false

    var body: some View {
        let target = state.resolvedBenchTarget
        Section {
            Button {
                guard let target else { return }
                trying = true
                Task {
                    let r = await state.bench.runCase(benchCase, target: target, models: state.models, remote: state.remote)
                    result = r
                    trying = false
                    onReply?(r.reply)
                }
            } label: {
                HStack {
                    Label(target.map { "Try on \(state.name(for: $0))" } ?? "Pick a model on the Benchmark tab", systemImage: "play.circle")
                    Spacer()
                    if trying { ProgressView() }
                }
            }
            .disabled(target == nil || trying || state.bench.isRunning || state.isGenerating || !benchCase.isValid)

            if let r = result {
                if let err = r.error {
                    Label(err, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.warn)
                } else {
                    Text(r.reply.isEmpty ? "(no reply)" : r.reply)
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink)
                        .textSelection(.enabled)
                    ForEach(Array(r.checks.enumerated()), id: \.offset) { item in
                        CheckOutcomeRow(outcome: item.element)
                    }
                    HStack {
                        Text(r.pass ? "Pass" : (r.score > 0 ? "Partial \(Int(r.score * 100))%" : "Fail"))
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(r.pass ? Theme.moss : Theme.warn)
                        Spacer()
                        Text(String(format: "%.1fs", r.seconds)).font(.caption.monospacedDigit()).foregroundStyle(Theme.inkSoft)
                    }
                }
            }
        } header: {
            Text("Try it")
        } footer: {
            Text("Uses the model and temperature picked on the Benchmark tab.")
        }
    }
}

struct CheckOutcomeRow: View {
    let outcome: CheckOutcome
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: outcome.pass ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(outcome.pass ? Theme.moss : Theme.warn)
            VStack(alignment: .leading, spacing: 1) {
                Text(outcome.label).font(.subheadline).foregroundStyle(Theme.ink)
                Text(outcome.detail).font(.caption).foregroundStyle(Theme.inkSoft)
            }
        }
    }
}
