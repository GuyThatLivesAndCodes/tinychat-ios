import SwiftUI

struct ChatView: View {
    @Environment(AppState.self) private var state
    var openModels: () -> Void

    @State private var draft = ""
    @FocusState private var composerFocused: Bool

    private var messages: [ChatMessage] { state.current?.messages ?? [] }

    var body: some View {
        ZStack {
            Theme.paper.ignoresSafeArea()

            if messages.isEmpty {
                EmptyChatView(openModels: openModels) { prompt in
                    draft = ""
                    state.send(prompt)
                }
            } else {
                transcript
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let err = state.errorBanner {
                    ErrorBanner(text: err) { withAnimation { state.errorBanner = nil } }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                Composer(draft: $draft, focused: $composerFocused)
            }
        }
        .animation(.snappy, value: state.errorBanner)
        .onChange(of: state.errorBanner) { _, new in
            guard new != nil else { return }
            Task {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if state.errorBanner == new { withAnimation { state.errorBanner = nil } }
            }
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(messages) { msg in
                        MessageRow(
                            message: msg,
                            isLast: msg.id == messages.last?.id,
                            isStreaming: state.isGenerating && msg.id == messages.last?.id,
                            onEdit: {
                                if let text = state.editLastUserMessage() {
                                    draft = text
                                    composerFocused = true
                                }
                            }
                        )
                        .id(msg.id)
                    }
                    Color.clear.frame(height: 4).id("bottom")
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .onChange(of: messages.last?.text) { _, _ in
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: messages.count) { _, _ in
                withAnimation(.snappy) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: composerFocused) { _, focused in
                guard focused else { return }
                Task {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    withAnimation(.snappy) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
        }
    }
}

// MARK: - Message row

struct MessageRow: View {
    @Environment(AppState.self) private var state
    let message: ChatMessage
    let isLast: Bool
    let isStreaming: Bool
    var onEdit: () -> Void

    @State private var copied = false

    var body: some View {
        if message.role == .user { userRow } else { assistantRow }
    }

    private var userRow: some View {
        HStack {
            Spacer(minLength: 48)
            Text(message.text)
                .font(.body)
                .foregroundStyle(.white)
                .textSelection(.enabled)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Theme.userBubble, in: BubbleShape(mine: true))
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
                    if isLast || isLastUser {
                        Button("Edit and resend", systemImage: "pencil", action: onEdit)
                            .disabled(state.isGenerating)
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) { state.deleteMessage(message) }
                        .disabled(state.isGenerating)
                }
        }
        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
    }

    private var isLastUser: Bool {
        state.current?.messages.last(where: { $0.role == .user })?.id == message.id
    }

    private var assistantRow: some View {
        HStack(alignment: .top, spacing: 10) {
            TinyMark(size: 26)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 6) {
                if message.text.isEmpty && isStreaming {
                    TypingDots()
                        .padding(.vertical, 8)
                        .accessibilityLabel(state.isLoadingModel ? "Waking up the model" : "TinyChat is typing")
                    if state.isLoadingModel {
                        Text("Waking up the model…")
                            .font(.footnote)
                            .foregroundStyle(Theme.inkSoft)
                    }
                } else if !message.text.isEmpty {
                    Text(message.text + (isStreaming ? " ▍" : ""))
                        .font(.body)
                        .foregroundStyle(Theme.ink)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let note = message.note {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.circle")
                        Text(note).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.footnote)
                    .foregroundStyle(Theme.warn)
                }

                if !isStreaming && (!message.text.isEmpty || message.note != nil) {
                    actions
                }
            }
            Spacer(minLength: 0)
        }
        .transition(.opacity)
    }

    private var actions: some View {
        HStack(spacing: 16) {
            if !message.text.isEmpty {
                Button {
                    UIPasteboard.general.string = message.text
                    copied = true
                    Task { try? await Task.sleep(nanoseconds: 1_400_000_000); copied = false }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                }
                .accessibilityLabel(copied ? "Copied" : "Copy reply")
            }
            if isLast {
                Button { state.regenerate() } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Try again")
                    .disabled(state.isGenerating)
            }
            if let label = message.modelLabel {
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSoft.opacity(0.8))
                    .lineLimit(1)
            }
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(Theme.inkSoft)
        .buttonStyle(.plain)
        .frame(minHeight: 28)
        .contentShape(Rectangle())
    }
}

/// Speech-bubble shape with a slightly tucked corner on the speaker's side.
struct BubbleShape: Shape {
    var mine: Bool
    func path(in rect: CGRect) -> Path {
        let big: CGFloat = 20, small: CGFloat = 6
        return Path(roundedRect: rect, cornerRadii: RectangleCornerRadii(
            topLeading: big,
            bottomLeading: mine ? big : small,
            bottomTrailing: mine ? small : big,
            topTrailing: big
        ))
    }
}

struct TypingDots: View {
    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<3) { i in
                    let wave = (sin(t * 5 - Double(i) * 0.7) + 1) / 2
                    Circle()
                        .fill(Theme.inkSoft)
                        .frame(width: 7, height: 7)
                        .opacity(0.35 + 0.65 * wave)
                        .offset(y: -3 * wave)
                }
            }
            .frame(height: 14)
        }
    }
}

struct ErrorBanner: View {
    let text: String
    var dismiss: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.bubble.fill").foregroundStyle(Theme.warn)
            Text(text)
                .font(.footnote)
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(Theme.inkSoft)
                    .frame(width: 28, height: 28)
            }
            .accessibilityLabel("Dismiss")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card).shadow(color: .black.opacity(0.08), radius: 8, y: 2))
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }
}
