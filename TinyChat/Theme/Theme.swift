import SwiftUI
import UIKit

/// Warm "paper and ember" palette. Feels like a notebook, not a dashboard.
enum Theme {
    static let paper = Color(light: 0xFBF6EE, dark: 0x161311)
    static let card = Color(light: 0xFFFFFF, dark: 0x221D1A)
    static let sunk = Color(light: 0xF2E9DD, dark: 0x2A2420)
    static let ink = Color(light: 0x2A211C, dark: 0xF3EAE0)
    static let inkSoft = Color(light: 0x7D6E63, dark: 0xA99B8F)
    static let line = Color(light: 0xE6DACB, dark: 0x3A322C)
    static let ember = Color(light: 0xD45F2A, dark: 0xF0874A)
    static let emberDeep = Color(light: 0xB8481B, dark: 0xD9682E)
    static let moss = Color(light: 0x5E7F4F, dark: 0x93B983)
    static let warn = Color(light: 0xB5562E, dark: 0xF2A27A)

    static let userBubble = LinearGradient(colors: [ember, emberDeep], startPoint: .topLeading, endPoint: .bottomTrailing)

    static func wordmark(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .serif) }
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { trait in
            let v = trait.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((v >> 16) & 0xFF) / 255,
                           green: CGFloat((v >> 8) & 0xFF) / 255,
                           blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        })
    }
}

/// Little round "T" mark used as TinyChat's avatar.
struct TinyMark: View {
    var size: CGFloat = 28
    var body: some View {
        ZStack {
            Circle().fill(Theme.userBubble)
            Text("t")
                .font(.system(size: size * 0.58, weight: .bold, design: .serif))
                .foregroundStyle(.white)
                .offset(y: -size * 0.04)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Primary pill button style.
struct EmberButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(Capsule().fill(Theme.userBubble))
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
}

struct SoftButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(Capsule().fill(Theme.sunk))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}
