import SwiftUI
import UIKit

/// One button look for the whole app (same as Android).
/// Kinds: coral primary, dark grey, outlined, and coral text for Delete.
/// Sizes: small 32, medium 40, large 48 points tall. Pressed buttons shrink and darken a little.
struct ProButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, outline, danger }
    enum Size {
        case small, medium, large
        var height: CGFloat { switch self { case .small: return 32; case .medium: return 40; case .large: return 48 } }
        var font: CGFloat { switch self { case .small: return 13; case .medium: return 15; case .large: return 17 } }
        var padding: CGFloat { switch self { case .small: return 10; case .medium: return 14; case .large: return 18 } }
        var radius: CGFloat { switch self { case .small: return 9; case .medium: return 11; case .large: return 14 } }
    }

    var kind: Kind = .secondary
    var size: Size = .medium
    /// Stretch to the full width (big actions at the bottom of a screen).
    var fill = false
    @Environment(\.isEnabled) private var isEnabled

    init(_ kind: Kind = .secondary, size: Size = .medium, fill: Bool = false) {
        self.kind = kind
        self.size = size
        self.fill = fill
    }

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: size.radius, style: .continuous)
        return configuration.label
            .font(.system(size: size.font, weight: kind == .primary ? .bold : .semibold))
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, size.padding)
            .frame(maxWidth: fill ? .infinity : nil)
            .frame(height: size.height)
            .background(background, in: shape)
            .overlay(shape.stroke(kind == .outline ? Color.white.opacity(0.3) : .clear, lineWidth: 1))
            .contentShape(shape)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .brightness(configuration.isPressed ? -0.08 : 0)
            .opacity(isEnabled ? 1 : 0.4)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private var foreground: Color {
        switch kind {
        case .primary: return .white
        case .secondary, .outline: return .white
        case .danger: return Pro.coral
        }
    }

    private var background: Color {
        switch kind {
        case .primary: return Pro.coral
        case .secondary: return Pro.panelRaised
        case .outline, .danger: return .clear
        }
    }
}

/// Round icon button: Done, back, undo and redo.
/// `fill` gives it a colored circle (Done is green); without it the icon sits on nothing.
struct ProIconButtonStyle: ButtonStyle {
    var size: CGFloat = 36
    var fill: Color?
    var iconColor: Color = .white
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(iconColor)
            .frame(width: size, height: size)
            .background(fill ?? .clear, in: Circle())
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .brightness(configuration.isPressed ? -0.08 : 0)
            .opacity(isEnabled ? 1 : 0.3)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == ProButtonStyle {
    static func pro(_ kind: ProButtonStyle.Kind = .secondary, size: ProButtonStyle.Size = .medium, fill: Bool = false) -> ProButtonStyle {
        ProButtonStyle(kind, size: size, fill: fill)
    }
}

extension ButtonStyle where Self == ProIconButtonStyle {
    static func proIcon(size: CGFloat = 36, fill: Color? = nil, iconColor: Color = .white) -> ProIconButtonStyle {
        ProIconButtonStyle(size: size, fill: fill, iconColor: iconColor)
    }
}
