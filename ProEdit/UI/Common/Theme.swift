import SwiftUI
import UIKit

/// Colour has meaning, the same on every screen (same as the Android app and the design).
enum Pro {
    /// The next step / main action. Only one coral button per screen.
    static let coral = Color(hex: 0xFF4F5A)
    /// What is selected.
    static let yellow = Color(hex: 0xFFC93C)
    /// Sound.
    static let blue = Color(hex: 0x4AA3FF)
    /// Voice recordings (a lighter blue: still sound).
    static let voice = Color(hex: 0x3FC8D8)
    /// Text and stickers on the timeline.
    static let text = Color(hex: 0x9B7BFF)
    /// On / done.
    static let green = Color(hex: 0x2FC58A)
    static let black = Color(hex: 0x0F1014)
    static let panel = Color(hex: 0x1F2128)
    static let panelRaised = Color(hex: 0x2A2D36)
    static let dim = Color(hex: 0x9A9DA8)
    static let card = Color(hex: 0x1B1D24)
    static let border = Color(hex: 0x1F2129)
    static let homeText = Color(hex: 0xECEEF3)
    static let tabOff = Color(hex: 0x8A8F9B)

    enum UI {
        static let coral = UIColor(hex: 0xFF4F5A)
        static let yellow = UIColor(hex: 0xFFC93C)
        static let blue = UIColor(hex: 0x4AA3FF)
        static let voice = UIColor(hex: 0x3FC8D8)
        static let text = UIColor(hex: 0x9B7BFF)
        static let black = UIColor(hex: 0x0F1014)
        static let panelRaised = UIColor(hex: 0x2A2D36)
        static let dim = UIColor(hex: 0x9A9DA8)
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

/// Big coral button: the main action of a screen.
struct CoralButtonStyle: ButtonStyle {
    var height: CGFloat = 52
    var radius: CGFloat = 16
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .frame(minHeight: height)
            .background(Pro.coral.opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// Outlined button for second choices.
struct OutlineButtonStyle: ButtonStyle {
    var height: CGFloat = 44
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(minHeight: height)
            .background(configuration.isPressed ? Pro.panelRaised : .clear)
            .overlay(Capsule().stroke(Color.white.opacity(0.35), lineWidth: 1))
            .clipShape(Capsule())
    }
}

/// Toast-like message at the bottom of a screen.
struct MessageBanner: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
