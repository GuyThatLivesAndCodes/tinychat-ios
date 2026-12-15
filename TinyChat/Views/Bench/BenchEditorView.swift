import SwiftUI

// Editing a benchmark: details -> cases -> one case (chat script + checks) -> one check.

struct BenchEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: Benchmark
    var onSave: (Benchmark) -> Void

    @State private var confirmDiscard = false
    @State private var original: Benchmark?

    private static let icons = ["slider.horizontal.3", "gauge.with.dots.needle.33percent", "brain.head.profile", "text.book.closed",
                                "function", "hand.raised.fill", "bubble.left.and.bubble.right", "pencil.and.scribble",
                                "globe.europe.africa", "list.number", "sparkles", "flask"]

    private var invalidCount: Int { draft.cases.filter { !$0.isValid }.count }
    private var categories: [String] { draft.categories }

    var body: some View {
        NavigationStack {
            Form {
                Section("Details") {
                    TextField("Name", text: $draft.name)
                        .font(.headline)
                    TextField("What it tests (optional)", text: $draft.blurb, axis: .vertical)
                        .lineLimit(1...4)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(Self.icons, id: \.self) { icon in
                                Button { draft.icon = icon } label: {
                                    Image(systemName: icon)
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(draft.icon == icon ? .white : Theme.ink)
                                        .frame(width: 40, height: 40)
                                        .background(
                                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                .fill(draft.icon == icon ? AnyShapeStyle(Theme.userBubble) : AnyShapeStyle(Theme.sunk))
                                        )
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(icon)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section {
                    ForEach($draft.cases) { $c in
                        NavigationLink {
                            CaseEditorView(benchCase: $c, categories: categories)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: c.isValid ? "text.bubble" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(c.isValid ? Theme.inkSoft : Theme.warn)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.name.isEmpty ? "Untitled case" : c.name).foregroundStyle(Theme.ink)
                                    Text("\(c.category) · \(c.checks.count) check\(c.checks.count == 1 ? "" : "s")\(c.isValid ? "" : " · needs a prompt and a check")")
                                        .font(.caption).foregroundStyle(c.isValid ? Theme.inkSoft : Theme.warn)
                                }
                            }
                        }
                    }
                    .onDelete { draft.cases.remove(atOffsets: $0) }
                    .onMove { draft.cases.move(fromOffsets: $0, toOffset: $1) }

                    Button {
                        let cat = draft.cases.last?.category ?? "General"
                        draft.cases.append(BenchCase(name: "Case \(draft.cases.count + 1)", category: cat,
                                                     turns: [.user("")], checks: [.contains([], "")]))
                    } label: {
                        Label("Add case", systemImage: "plus.circle.fill")
                    }
                } header: {
                    HStack {
                        Text("Cases (\(draft.cases.count))")
                        Spacer()
                        EditButton().font(.caption).textCase(nil)
                    }
                } footer: {
                    if invalidCount > 0 {
                        Text("\(invalidCount) case\(invalidCount == 1 ? " is" : "s are") unfinished and will be skipped when you run.")
                            .foregroundStyle(Theme.warn)
                    } else {
                        Text("Scores are averaged per category, then across categories.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Backdrop(intensity: 0.5))
            .navigationTitle("Edit benchmark")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if draft != original { confirmDiscard = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var b = draft
                        b.name = b.name.trimmingCharacters(in: .whitespaces).isEmpty ? "My benchmark" : b.name
                        onSave(b)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) { dismiss() }
            }
        }
        .interactiveDismissDisabled(draft != original)
        .onAppear { if original == nil { original = draft } }
    }
}

// MARK: - One case

struct CaseEditorView: View {
    @Binding var benchCase: BenchCase
    let categories: [String]
    @State private var sampleReply = ""

    var body: some View {
        Form {
            Section("Case") {
                TextField("Name", text: $benchCase.name)
                HStack {
                    TextField("Category", text: $benchCase.category)
                    if !categories.isEmpty {
                        Menu {
                            ForEach(categories, id: \.self) { cat in
                                Button(cat) { benchCase.category = cat }
                            }
                        } label: {
                            Image(systemName: "chevron.up.chevron.down").foregroundStyle(Theme.inkSoft)
                        }
                        .accessibilityLabel("Pick a category")
                    }
                }
                Stepper(value: $benchCase.maxTokens, in: 16...512, step: 16) {
                    LabeledContent("Longest reply", value: "\(benchCase.maxTokens) tokens")
                }
                Toggle("Partial credit", isOn: $benchCase.partial)
            }

            Section {
                ForEach(benchCase.turns.indices, id: \.self) { i in
                    TurnEditorRow(turn: turnBinding(i), isLast: i == benchCase.turns.count - 1)
                }
                .onDelete { idx in
                    benchCase.turns.remove(atOffsets: idx)
                    if benchCase.turns.isEmpty { benchCase.turns = [.user("")] }
                }
                HStack(spacing: 16) {
                    Button { benchCase.turns.append(.assistant("")) } label: {
                        Label("TinyChat line", systemImage: "plus.bubble")
                    }
                    .buttonStyle(.borderless)
                    Button { benchCase.turns.append(.user("")) } label: {
                        Label("Your line", systemImage: "plus.bubble.fill")
                    }
                    .buttonStyle(.borderless)
                }
                .font(.subheadline)
            } header: {
                Text("Conversation")
            } footer: {
                Text(benchCase.turns.last?.role == .user
                     ? "The model replies to your last line, and that reply is what gets scored. Scripted TinyChat lines in between let you test memory, pushback and owning mistakes."
                     : "The last line has to be yours, so the model has something to answer.")
                    .foregroundStyle(benchCase.turns.last?.role == .user ? Theme.inkSoft : Theme.warn)
            }

            Section {
                ForEach($benchCase.checks) { $k in
                    NavigationLink {
                        CheckEditorView(check: $k, sampleReply: $sampleReply)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(k.displayLabel).foregroundStyle(Theme.ink)
                                Text(k.type.title).font(.caption).foregroundStyle(Theme.inkSoft)
                            }
                        } icon: {
                            Image(systemName: k.type.icon).foregroundStyle(Theme.ember)
                        }
                    }
                }
                .onDelete { benchCase.checks.remove(atOffsets: $0) }

                Menu {
                    ForEach(CheckType.allCases) { t in
                        Button(t.title, systemImage: t.icon) { benchCase.checks.append(Self.starter(t)) }
                    }
                } label: {
                    Label("Add check", systemImage: "plus.circle.fill")
                }
            } header: {
                Text("Checks")
            } footer: {
                Text(benchCase.partial ? "Earns the share of checks that pass." : "Every check has to pass for the case to count.")
            }

            TryCaseSection(benchCase: benchCase) { reply in sampleReply = reply }
        }
        .scrollContentBackground(.hidden)
        .background(Backdrop(intensity: 0.5))
        .navigationTitle(benchCase.name.isEmpty ? "Case" : benchCase.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Index-safe binding, so deleting a line never reads past the end of the array.
    private func turnBinding(_ i: Int) -> Binding<ChatTurn> {
        Binding(get: { i < benchCase.turns.count ? benchCase.turns[i] : .user("") },
                set: { if i < benchCase.turns.count { benchCase.turns[i] = $0 } })
    }

    static func starter(_ t: CheckType) -> BenchCheck {
        switch t {
        case .wordCount: return BenchCheck(type: t, min: 1, max: 50)
        case .sentenceCount: return BenchCheck(type: t, min: 1, max: 5)
        case .numberedItems: return BenchCheck(type: t, min: 3, max: 3)
        case .json: return BenchCheck(type: t, keys: ["name"])
        default: return BenchCheck(type: t)
        }
    }
}

struct TurnEditorRow: View {
    @Binding var turn: ChatTurn
    let isLast: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Speaker", selection: $turn.role) {
                Text("You").tag(ChatRole.user)
                Text("TinyChat").tag(ChatRole.assistant)
                Text("System").tag(ChatRole.system)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            TextField(turn.role == .user ? (isLast ? "The question to score" : "Something you say") : "What TinyChat said",
                      text: $turn.text, axis: .vertical)
                .lineLimit(1...8)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - One check

struct CheckEditorView: View {
    @Binding var check: BenchCheck
    @Binding var sampleReply: String

    private var patternsText: Binding<String> {
        Binding(get: { check.patterns.joined(separator: "\n") },
                set: { check.patterns = $0.components(separatedBy: "\n").filter { !$0.isEmpty } })
    }

    private var keysText: Binding<String> {
        Binding(get: { check.keys.joined(separator: ", ") },
                set: { check.keys = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } })
    }

    private var badPatterns: [String] {
        let list = check.type.usesPattern ? [check.text] : check.type.usesPatterns ? check.patterns : []
        return list.filter { !$0.isEmpty && !BenchScorer.isValidPattern($0) }
    }

    var body: some View {
        Form {
            Section {
                Picker("Type", selection: $check.type) {
                    ForEach(CheckType.allCases) { t in
                        Label(t.title, systemImage: t.icon).tag(t)
                    }
                }
                .pickerStyle(.navigationLink)
                TextField(check.autoLabel, text: $check.label)
            } header: {
                Text("Check")
            } footer: {
                Text("Label is optional. Leave it blank and one is written for you.")
            }

            Section {
                if check.type.usesPatterns {
                    TextEditor(text: patternsText)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 90)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                if check.type.usesPattern {
                    TextField("^YES[.!]?$", text: $check.text)
                        .font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                if check.type.usesText {
                    TextField("Here it is:", text: $check.text)
                }
                if check.type.usesRange {
                    OptionalIntRow(title: "At least", value: $check.min)
                    OptionalIntRow(title: "At most", value: $check.max)
                }
                if check.type.usesRatio {
                    VStack(alignment: .leading) {
                        LabeledContent("Minimum distinct", value: "\(Int(check.ratio * 100))%")
                        Slider(value: $check.ratio, in: 0.3...1.0, step: 0.05)
                    }
                }
                if check.type.usesKeys {
                    TextField("name, age", text: keysText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                if check.type.usesCase {
                    Toggle("Match case", isOn: $check.caseSensitive)
                }
                if !badPatterns.isEmpty {
                    Label("Not a valid pattern, so it's matched as plain text: \(badPatterns.joined(separator: ", "))",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(Theme.warn)
                }
            } header: {
                Text(check.type.title)
            } footer: {
                Text(check.type.help)
            }

            Section {
                TextField("Paste or type a reply to test", text: $sampleReply, axis: .vertical)
                    .lineLimit(2...8)
                if !sampleReply.isEmpty {
                    let outcome = BenchScorer.run(check, on: sampleReply)
                    let pass = outcome.0
                    let detail = outcome.1
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pass ? "Passes" : "Fails").fontWeight(.semibold)
                            Text(detail).font(.caption).foregroundStyle(Theme.inkSoft)
                        }
                    } icon: {
                        Image(systemName: pass ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(pass ? Theme.moss : Theme.warn)
                    }
                }
            } header: {
                Text("Test it")
            } footer: {
                Text("Checks run instantly against this text. Use Try it on the case to fill it with a real reply.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Backdrop(intensity: 0.5))
        .navigationTitle(check.type.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct OptionalIntRow: View {
    let title: String
    @Binding var value: Int?

    var body: some View {
        HStack {
            Toggle(isOn: Binding(get: { value != nil }, set: { value = $0 ? (value ?? 1) : nil })) {
                Text(title)
            }
            .fixedSize()
            Spacer()
            if let v = value {
                Stepper(value: Binding(get: { v }, set: { value = $0 }), in: 0...2000) {
                    Text("\(v)").monospacedDigit().foregroundStyle(Theme.ink)
                }
                .fixedSize()
            } else {
                Text("No limit").foregroundStyle(Theme.inkSoft)
            }
        }
    }
}
