import SwiftUI

struct BenchHomeView: View {
    @Environment(AppState.self) private var state
    @State private var editing: Benchmark?
    @State private var showRun = false
    @State private var path: [UUID] = []

    private var bench: BenchStore { state.bench }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    RunSetupCard()

                    if bench.live != nil {
                        LiveRunBanner { showRun = true }
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    sectionTitle("Presets", subtitle: "Read-only. Duplicate one to make it yours.")
                    GlassGroup(spacing: 12) {
                        VStack(spacing: 12) {
                            ForEach(BenchPresets.all) { b in
                                NavigationLink(value: b.id) { BenchCard(benchmark: b) }
                                    .buttonStyle(PressableStyle())
                            }
                        }
                    }

                    HStack(alignment: .firstTextBaseline) {
                        sectionTitle("Yours", subtitle: nil)
                        Spacer()
                        Button {
                            editing = bench.blank()
                        } label: {
                            Label("New", systemImage: "plus")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .glassCapsule(tint: Theme.ember)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.ember)
                    }

                    if bench.custom.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Nothing here yet")
                                .font(.headline)
                                .foregroundStyle(Theme.ink)
                            Text("Tap New to build a benchmark from scratch, or open a preset and hit Duplicate to tweak it. Any prompt, any check, any model.")
                                .font(.subheadline)
                                .foregroundStyle(Theme.inkSoft)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glassCard()
                    } else {
                        VStack(spacing: 12) {
                            ForEach(bench.custom) { b in
                                NavigationLink(value: b.id) { BenchCard(benchmark: b) }
                                    .buttonStyle(PressableStyle())
                                    .contextMenu {
                                        Button("Edit", systemImage: "pencil") { editing = b }
                                        Button("Duplicate", systemImage: "plus.square.on.square") { editing = bench.duplicate(b) }
                                        Button("Delete", systemImage: "trash", role: .destructive) { bench.delete(b) }
                                    }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .animation(.snappy, value: bench.live != nil)
            }
            .background(Backdrop(intensity: 0.8))
            .navigationTitle("Benchmark")
            .navigationDestination(for: UUID.self) { id in
                BenchDetailView(benchmarkID: id, onEdit: { editing = $0 }, onRun: { showRun = true })
            }
        }
        .sheet(item: $editing) { draft in
            BenchEditorView(draft: draft) { saved in
                bench.save(saved)
            }
        }
        .sheet(isPresented: $showRun) { BenchRunView() }
        .task { if state.remoteModels.isEmpty { await state.refreshRemoteModels() } }
    }

    private func sectionTitle(_ title: String, subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(Theme.wordmark(22))
                .foregroundStyle(Theme.ink)
            if let subtitle {
                Text(subtitle).font(.footnote).foregroundStyle(Theme.inkSoft)
            }
        }
    }
}

// MARK: - Model + temperature picker

struct RunSetupCard: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var bench = state.bench
        let targets = state.benchTargets
        let current = state.resolvedBenchTarget

        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Test on")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.inkSoft)
                Spacer()
                if targets.isEmpty {
                    Text("No models yet")
                        .font(.subheadline)
                        .foregroundStyle(Theme.inkSoft)
                } else {
                    Menu {
                        let local = targets.filter { !$0.target.isOnline }
                        let online = targets.filter { $0.target.isOnline }
                        if !local.isEmpty {
                            Section("On this phone") { options(local, current) }
                        }
                        if !online.isEmpty {
                            Section("Online") { options(online, current) }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: current?.isOnline == true ? "globe" : "iphone")
                                .foregroundStyle(Theme.ember)
                            Text(current.map(state.name(for:)) ?? "Pick a model")
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.inkSoft)
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .glassCapsule()
                    }
                    .disabled(bench.isRunning)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Temperature")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.inkSoft)
                    Spacer()
                    Text(String(format: "%.2f", bench.temperature))
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(Theme.ink)
                }
                Slider(value: $bench.temperature, in: 0...0.2, step: 0.01) {
                    Text("Temperature")
                } minimumValueLabel: {
                    Text("0").font(.caption2).foregroundStyle(Theme.inkSoft)
                } maximumValueLabel: {
                    Text("0.2").font(.caption2).foregroundStyle(Theme.inkSoft)
                }
                .disabled(bench.isRunning)
                Text(bench.temperature == 0 ? "0 is greedy: same model, same answer, every time." : "A little randomness. Run twice to see how stable it is.")
                    .font(.caption)
                    .foregroundStyle(Theme.inkSoft)
            }

            if targets.isEmpty {
                Text("Download a model in Settings › Models, or check your connection for online models.")
                    .font(.caption)
                    .foregroundStyle(Theme.warn)
            }
        }
        .padding(18)
        .glassCard(cornerRadius: 26)
    }

    @ViewBuilder
    private func options(_ list: [TargetOption], _ current: ModelTarget?) -> some View {
        ForEach(list) { opt in
            Button {
                state.bench.target = opt.target
            } label: {
                if opt.target == current {
                    Label(opt.name, systemImage: "checkmark")
                } else {
                    Text(opt.name)
                }
            }
        }
    }
}

// MARK: - Cards

struct BenchCard: View {
    @Environment(AppState.self) private var state
    let benchmark: Benchmark

    var body: some View {
        let last = state.bench.lastRun(for: benchmark.id)
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: benchmark.icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.userBubble))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(benchmark.name)
                        .font(.headline)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if benchmark.isPreset {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(Theme.inkSoft)
                            .accessibilityLabel("Preset")
                    }
                }
                if !benchmark.blurb.isEmpty {
                    Text(benchmark.blurb)
                        .font(.subheadline)
                        .foregroundStyle(Theme.inkSoft)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Text("\(benchmark.cases.count) case\(benchmark.cases.count == 1 ? "" : "s") · \(benchmark.categories.prefix(3).joined(separator: ", "))\(benchmark.categories.count > 3 ? "…" : "")")
                    .font(.caption)
                    .foregroundStyle(Theme.inkSoft.opacity(0.85))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let score = last?.overall {
                ScoreBadge(score: score)
            } else {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.inkSoft)
                    .padding(.top, 4)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .glassCard(cornerRadius: 22, interactive: true)
    }
}

struct ScoreBadge: View {
    let score: Double
    var body: some View {
        Text("\(Int(score.rounded()))")
            .font(.system(.subheadline, design: .rounded).weight(.bold).monospacedDigit())
            .foregroundStyle(.white)
            .frame(minWidth: 40, minHeight: 28)
            .padding(.horizontal, 4)
            .background(Capsule().fill(ScoreColor.of(score)))
            .accessibilityLabel("Last score \(Int(score.rounded()))")
    }
}

enum ScoreColor {
    static func of(_ score: Double) -> Color {
        switch score {
        case 75...: return Theme.moss
        case 45..<75: return Color(light: 0xC98A1B, dark: 0xE8B44F)
        default: return Theme.warn
        }
    }
}

struct LiveRunBanner: View {
    @Environment(AppState.self) private var state
    var open: () -> Void

    var body: some View {
        if let live = state.bench.live {
            Button(action: open) {
                HStack(spacing: 12) {
                    if state.bench.isRunning {
                        ProgressView(value: Double(live.run.results.count), total: Double(max(1, live.total)))
                            .progressViewStyle(.circular)
                            .tint(Theme.ember)
                    } else {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.moss).font(.title3)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.bench.isRunning ? "Running \(live.run.benchmarkName)" : "\(live.run.benchmarkName) finished")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.ink)
                        Text(state.bench.isRunning
                             ? "\(live.run.results.count) of \(live.total) · \(live.run.modelName)"
                             : live.run.overall.map { "Score \(Int($0.rounded())) · \(live.run.modelName)" } ?? live.run.modelName)
                            .font(.caption)
                            .foregroundStyle(Theme.inkSoft)
                    }
                    Spacer()
                    Text(state.bench.isRunning ? "Watch" : "See results")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.ember)
                }
                .padding(14)
                .glassCard(cornerRadius: 20, tint: Theme.ember, interactive: true)
            }
            .buttonStyle(.plain)
        }
    }
}
