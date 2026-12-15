import SwiftUI

struct Composer: View {
    @Environment(AppState.self) private var state
    @Binding var draft: String
    var focused: FocusState<Bool>.Binding

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !state.isGenerating
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField(placeholder, text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .font(.body)
                .foregroundStyle(Theme.ink)
                .focused(focused)
                .padding(.leading, 16)
                .padding(.trailing, 4)
                .padding(.vertical, 11)
                .accessibilityLabel("Message")

            Group {
                if state.isGenerating {
                    Button {
                        state.stop()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.ink)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Theme.sunk))
                    }
                    .accessibilityLabel("Stop")
                } else {
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(canSend ? AnyShapeStyle(Theme.userBubble) : AnyShapeStyle(Theme.line)))
                    }
                    .disabled(!canSend)
                    .accessibilityLabel("Send")
                }
            }
            .padding(.trailing, 6)
            .padding(.bottom, 6)
            .transition(.scale.combined(with: .opacity))
        }
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Theme.card)
                .shadow(color: .black.opacity(0.06), radius: 10, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(focused.wrappedValue ? Theme.ember.opacity(0.45) : Theme.line, lineWidth: 1)
        )
        .animation(.snappy(duration: 0.2), value: state.isGenerating)
        .animation(.easeOut(duration: 0.15), value: focused.wrappedValue)
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .background(Theme.paper.opacity(0.96).ignoresSafeArea(edges: .bottom))
    }

    private var placeholder: String {
        switch state.mode {
        case .onDevice: return state.canChat ? "Say something…" : "Download a model to start"
        case .online: return state.canChat ? "Say something…" : "Set up online mode to start"
        }
    }

    private func send() {
        guard canSend else { return }
        let text = draft
        draft = ""
        state.send(text)
    }
}
