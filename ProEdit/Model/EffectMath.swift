import Foundation

/// How the picture moves for a video effect at one moment.
/// translateX / translateY are parts of the frame width / height (positive = right / down),
/// rotationDeg is clockwise. Scale and rotation are around the frame center, then it moves.
struct EffectTransform: Equatable {
    var scale: Float = 1
    var translateX: Float = 0
    var translateY: Float = 0
    var rotationDeg: Float = 0

    var isIdentity: Bool { scale == 1 && translateX == 0 && translateY == 0 && rotationDeg == 0 }
    static let identity = EffectTransform()
}

/// The one place the video effects are worked out, so preview and saved video match.
/// Same numbers as the Android app.
enum EffectMath {
    /// Zoom in: up to +20% at full strength by the end of the clip.
    static let maxZoom: Float = 0.20
    /// Shake: how far the picture moves at full strength (part of the frame size).
    static let shakeMove: Float = 0.025
    static let shakeTurnDeg: Float = 1.5

    /// - timeMs: time inside the clip (timeline time, after speed)
    /// - durationMs: the clip's length on the timeline
    static func transform(_ effect: VideoEffectId, strength: Float, timeMs: Int64, durationMs: Int64) -> EffectTransform {
        let s = strength.clamped(0, 1)
        if s == 0 { return .identity }
        switch effect {
        case .none:
            return .identity
        case .zoomIn:
            let p = durationMs <= 0 ? 1 : (Float(timeMs) / Float(durationMs)).clamped(0, 1)
            let eased = p * p * (3 - 2 * p) // smooth start and end
            return EffectTransform(scale: 1 + maxZoom * s * eased)
        case .shake:
            // A sum of sines at unrelated speeds: smooth, never repeating in an obvious way.
            let t = Double(timeMs) / 1000
            func wave(_ a: Double, _ fa: Double, _ b: Double, _ fb: Double, _ phase: Double) -> Float {
                Float(a * sin(2 * .pi * fa * t + phase) + b * sin(2 * .pi * fb * t + phase * 1.7))
            }
            let move = shakeMove * s
            return EffectTransform(
                // Zoom a little so the moving, tilted picture never shows its edges.
                scale: 1 + 2.5 * move + 0.06 * s,
                translateX: move * wave(0.6, 7.3, 0.4, 11.1, 0),
                translateY: move * wave(0.6, 6.1, 0.4, 13.7, 0.7),
                rotationDeg: shakeTurnDeg * s * wave(0.7, 5.3, 0.3, 9.7, 0.4))
        }
    }
}
