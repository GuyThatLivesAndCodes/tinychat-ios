import SwiftUI

struct EmptyChatView: View {
    @Environment(AppState.self) private var state
    var openModels: () -> Void
    var onPick: (String) -> Void

    struct Starter: Hashable { let icon: String; let text: String }

    private static let starters: [Starter] = [
        Starter(icon: "cloud.rain", text: "It's raining all day. Give me 3 ideas for things to do inside."),
        Starter(icon: "heart", text: "I just moved to a new city and I'm feeling kind of lonely."),
        Starter(icon: "globe.europe.africa", text: "What's the capital of Australia?"),
        Starter(icon: "face.smiling", text: "Tell me a joke. A bad one is fine."),
        Starter(icon: "pencil.and.scribble", text: "Write a short poem about a cat who hates Mondays."),
        Starter(icon: "lightbulb", text: "Explain how rainbows work like I'm ten.")
    ]

    @State private var picks: [Starter] = Array(EmptyChatView.starters.shuffled().prefix(4))

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Spacer(minLength: 24)

                TinyMark(size: 56)
                    .shadow(color: Theme.ember.opacity(0.25), radius: 16, y: 6)

                VStack(spacing: 8) {
                    Text(greeting)
                        .font(Theme.wordmark(30))
                        .foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.center)
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(Theme.inkSoft)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                }

                if state.canChat {
                    starterGrid
                } else {
                    SetupCard(openModels: openModels)
                }

                Spacer(minLength: 12)
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        switch h {
        case 5..<12: return "Morning. What's up?"
        case 12..<17: return "Hey. What's on your mind?"
        case 17..<22: return "Evening. Want to talk?"
        default: return "Up late? Me too."
        }
    }

    private var subtitle: String {
        switch state.mode {
        case .onDevice:
            return "I'm TinyChat, a very small language model living right here on your phone. No internet needed. I get things wrong sometimes, so double-check anything important."
        case .online:
            return "I'm TinyChat, answering from guythatlives.net. I get things wrong sometimes, so double-check anything important."
        }
    }

    private var starterGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(picks, id: \.self) { item in
                Button { onPick(item.text) } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: item.icon)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Theme.ember)
                        Text(item.text)
                            .font(.subheadline)
                            .foregroundStyle(Theme.ink)
                            .multilineTextAlignment(.leading)
                            .lineLimit(4)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, minHeight: 116, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.line))
                }
                .buttonStyle(PressableStyle())
            }
        }
    }
}

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
}

/// Shown when there's nothing to chat with yet.
struct SetupCard: View {
    @Environment(AppState.self) private var state
    var openModels: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if state.mode == .onDevice {
                let featured = ModelCatalog.featured[0]
                Label("Bring me onto your phone", systemImage: "arrow.down.circle.fill")
                    .font(.headline)
                    .foregroundStyle(Theme.ink)
                Text("\(featured.name) is about \(featured.sizeLabel). Download it once and we can chat anywhere, even in airplane mode.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)

                DownloadButton(model: featured)

                Button("Use the online version instead") {
                    state.mode = .online
                    if !state.remote.isConfigured { openModels() }
                }
                .buttonStyle(SoftButtonStyle())
            } else {
                Label("Connect to TinyChat online", systemImage: "globe")
                    .font(.headline)
                    .foregroundStyle(Theme.ink)
                Text("Add the TinyChat server address and I'll reply from there. Or download me and skip the internet entirely.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Set up online mode", action: openModels)
                    .buttonStyle(EmberButtonStyle())
                Button("Run on this phone instead") { state.mode = .onDevice }
                    .buttonStyle(SoftButtonStyle())
            }
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.line))
    }
}

/// Download / progress / use button for one model. Used in the setup card and the library.
struct DownloadButton: View {
    @Environment(AppState.self) private var state
    let model: LocalModel

    var body: some View {
        let dl = state.models.downloads[model.id]
        Group {
            switch dl {
            case .some(.downloading(let p, let got, let total)):
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: p)
                        .tint(Theme.ember)
                    HStack {
                        Text(progressText(got, total))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Theme.inkSoft)
                        Spacer()
                        Button("Cancel") { state.models.cancelDownload(model) }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderless)
                    }
                }
                .padding(.vertical, 4)
            case .some(.failed(let why)):
                VStack(alignment: .leading, spacing: 8) {
                    Text("Download failed: \(why)")
                        .font(.caption)
                        .foregroundStyle(Theme.warn)
                    Button("Try again") { state.models.download(model) }
                        .buttonStyle(EmberButtonStyle())
                }
            case .none:
                if state.models.isInstalled(model) {
                    Button {
                        state.activeModelID = model.id
                        state.mode = .onDevice
                    } label: {
                        Label("Ready. Let's talk", systemImage: "checkmark")
                    }
                    .buttonStyle(EmberButtonStyle())
                } else {
                    Button {
                        state.models.download(model)
                    } label: {
                        Label("Download \(model.sizeBytes > 0 ? "(\(model.sizeLabel))" : "")", systemImage: "arrow.down")
                    }
                    .buttonStyle(EmberButtonStyle())
                }
            }
        }
        .animation(.snappy, value: dl)
        .onChange(of: state.models.isInstalled(model)) { _, installed in
            // First model on the phone becomes the active one automatically.
            if installed, state.activeModel.map(state.models.isInstalled) != true {
                state.activeModelID = model.id
            }
        }
    }

    private func progressText(_ got: Int64, _ total: Int64) -> String {
        let g = ByteCountFormatter.string(fromByteCount: got, countStyle: .file)
        guard total > 0 else { return g }
        return "\(g) of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
    }
}
