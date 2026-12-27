import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    var embedded = false
    @State private var confirmWipe = false

    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    var body: some View {
        if embedded {
            form
        } else {
            NavigationStack { form }
                .presentationDragIndicator(.visible)
        }
    }

    private var form: some View {
        @Bindable var state = state
        return Form {
                AccountSection()

                Section {
                    NavigationLink {
                        ModelLibraryView(embedded: true)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: state.mode.icon)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 30, height: 30)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.userBubble))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Models").foregroundStyle(Theme.ink)
                                Text("\(state.mode.label) · \(state.engineLabel)")
                                    .font(.caption)
                                    .foregroundStyle(Theme.inkSoft)
                            }
                        }
                    }
                }

                Section {
                    ZStack(alignment: .topLeading) {
                        if state.generation.systemPrompt.isEmpty {
                            Text("Optional. For example: \"You're upbeat and keep answers short.\"")
                                .foregroundStyle(Theme.inkSoft.opacity(0.7))
                                .padding(.top, 8).padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $state.generation.systemPrompt)
                            .frame(minHeight: 90)
                            .scrollContentBackground(.hidden)
                    }
                } header: {
                    Text("Personality")
                } footer: {
                    Text("A note TinyChat reads before every chat. Leave it empty for its natural voice.")
                }

                Section {
                    SliderRow(title: "Creativity", value: $state.generation.temperature, range: 0...1.5, step: 0.05,
                              format: { String(format: "%.2f", $0) },
                              hint: "Low is focused and repeatable. High is playful and more random.")
                    SliderRow(title: "Repeat penalty", value: $state.generation.repeatPenalty, range: 1.0...1.5, step: 0.01,
                              format: { String(format: "%.2f", $0) },
                              hint: "Nudges it away from saying the same thing twice.")
                    SliderRow(title: "Top-p", value: $state.generation.topP, range: 0.5...1.0, step: 0.01,
                              format: { String(format: "%.2f", $0) }, hint: nil)
                    Stepper(value: $state.generation.topK, in: 1...200, step: 5) {
                        LabeledContent("Top-k", value: "\(state.generation.topK)")
                    }
                    Stepper(value: $state.generation.maxReplyTokens, in: 64...512, step: 32) {
                        LabeledContent("Longest reply", value: "\(state.generation.maxReplyTokens) tokens")
                    }
                    Button("Reset to TinyChat defaults") {
                        let prompt = state.generation.systemPrompt
                        state.generation = GenerationSettings()
                        state.generation.systemPrompt = prompt
                    }
                    .disabled(state.generation == {
                        var d = GenerationSettings(); d.systemPrompt = state.generation.systemPrompt; return d
                    }())
                } header: {
                    Text("How it talks")
                } footer: {
                    Text("Defaults match the model card: 0.8 creativity, top-k 40, top-p 0.95, repeat 1.1.")
                }

                Section("Feel") {
                    Toggle("Haptics", isOn: $state.hapticsOn)
                }

                Section {
                    Button("Delete all chats", role: .destructive) { confirmWipe = true }
                        .disabled(state.conversations.isEmpty)
                } footer: {
                    Text("Chats are only stored on this phone.")
                }

                Section("About") {
                    LabeledContent("Version", value: version)
                    if let url = URL(string: "https://huggingface.co/GuyThatLives/TinyChat-V14") {
                        Link(destination: url) {
                            Label("TinyChat on Hugging Face", systemImage: "arrow.up.right.square")
                        }
                    }
                    Text("TinyChat is a tiny language model trained from scratch. It's small enough to live on your phone, so be kind to it when it gets things wrong.")
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSoft)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Backdrop(intensity: 0.5))
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(embedded ? .large : .inline)
            .toolbar {
                if !embedded {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }.fontWeight(.semibold)
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { hideKeyboard() }
                }
            }
            .confirmationDialog("Delete every chat?", isPresented: $confirmWipe, titleVisibility: .visible) {
                Button("Delete all chats", role: .destructive) { state.deleteAllChats() }
            } message: {
                Text("This can't be undone.")
            }
    }

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String
    let hint: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(Theme.inkSoft)
            }
            Slider(value: $value, in: range, step: step)
            if let hint {
                Text(hint).font(.caption).foregroundStyle(Theme.inkSoft)
            }
        }
        .padding(.vertical, 2)
    }
}
