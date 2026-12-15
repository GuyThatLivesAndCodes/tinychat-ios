import SwiftUI

// Liquid Glass on iOS 26, frosted material on iOS 17–18. Every glass surface in the app goes through here.

extension View {
    /// A floating glass card.
    @ViewBuilder
    func glassCard(cornerRadius: CGFloat = 22, tint: Color? = nil, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(Self.glass(tint: tint, interactive: interactive), in: .rect(cornerRadius: cornerRadius))
        } else {
            legacyCard(cornerRadius: cornerRadius, tint: tint)
        }
        #else
        legacyCard(cornerRadius: cornerRadius, tint: tint)
        #endif
    }

    @ViewBuilder
    private func legacyCard(cornerRadius: CGFloat, tint: Color?) -> some View {
            self
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .background((tint ?? .clear).opacity(0.12), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(Theme.line.opacity(0.7), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
    }

    /// A glass capsule (pills, chips, small floating controls).
    @ViewBuilder
    func glassCapsule(tint: Color? = nil, interactive: Bool = true) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(Self.glass(tint: tint, interactive: interactive), in: .capsule)
        } else {
            legacyCapsule(tint: tint)
        }
        #else
        legacyCapsule(tint: tint)
        #endif
    }

    private func legacyCapsule(tint: Color?) -> some View {
        self
            .background(.ultraThinMaterial, in: Capsule())
            .background((tint ?? .clear).opacity(0.18), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.line.opacity(0.7), lineWidth: 0.5))
    }

    /// A glass circle (icon buttons).
    @ViewBuilder
    func glassCircle(tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(Self.glass(tint: tint, interactive: true), in: .circle)
        } else {
            legacyCircle(tint: tint)
        }
        #else
        legacyCircle(tint: tint)
        #endif
    }

    private func legacyCircle(tint: Color?) -> some View {
        self.background(.ultraThinMaterial, in: Circle())
            .background((tint ?? .clear).opacity(0.25), in: Circle())
    }

    /// Prominent tinted button on iOS 26, our ember pill elsewhere.
    @ViewBuilder
    func primaryAction() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glassProminent).tint(Theme.ember).controlSize(.large)
        } else {
            self.buttonStyle(EmberButtonStyle())
        }
        #else
        self.buttonStyle(EmberButtonStyle())
        #endif
    }

    /// Secondary glass button on iOS 26, soft pill elsewhere.
    @ViewBuilder
    func secondaryAction() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glass).controlSize(.large)
        } else {
            self.buttonStyle(SoftButtonStyle())
        }
        #else
        self.buttonStyle(SoftButtonStyle())
        #endif
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    fileprivate static func glass(tint: Color?, interactive: Bool) -> Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint.opacity(0.35)) }
        if interactive { g = g.interactive() }
        return g
    }
    #endif
}

/// Groups nearby glass shapes so they blend like one material on iOS 26.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Warm paper with soft ember light. Gives glass something to refract.
struct Backdrop: View {
    var intensity: Double = 1
    var body: some View {
        ZStack {
            Theme.paper
            RadialGradient(colors: [Theme.ember.opacity(0.16 * intensity), .clear],
                           center: .topTrailing, startRadius: 10, endRadius: 420)
            RadialGradient(colors: [Color(light: 0xF4B183, dark: 0x6B3A22).opacity(0.22 * intensity), .clear],
                           center: .bottomLeading, startRadius: 10, endRadius: 480)
        }
        .ignoresSafeArea()
    }
}

/// Full-width label for buttons that should stretch (works with both glass and fallback styles).
struct WideLabel: View {
    let title: String
    var systemImage: String?
    var body: some View {
        HStack(spacing: 8) {
            if let systemImage { Image(systemName: systemImage) }
            Text(title)
        }
        .font(.body.weight(.semibold))
        .frame(maxWidth: .infinity)
    }
}
