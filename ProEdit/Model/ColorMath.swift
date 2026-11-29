import CoreImage
import Foundation

/// Filter looks. Each is a set of adjustments, mixed in by "strength".
enum FilterPreset: String, Codable, CaseIterable, Identifiable {
    case original, vivid, warm, cool, mono, vintage, fade, drama

    var id: String { rawValue }

    var label: String {
        switch self {
        case .original: return "Original"
        case .vivid: return "Vivid"
        case .warm: return "Warm"
        case .cool: return "Cool"
        case .mono: return "B&W"
        case .vintage: return "Vintage"
        case .fade: return "Fade"
        case .drama: return "Drama"
        }
    }

    // brightness, contrast, saturation, warmth, sepia
    var values: (b: Float, c: Float, s: Float, w: Float, sepia: Float) {
        switch self {
        case .original: return (0, 0, 0, 0, 0)
        case .vivid: return (0, 0.15, 0.4, 0, 0)
        case .warm: return (0, 0, 0.1, 0.6, 0)
        case .cool: return (0, 0.05, 0, -0.6, 0)
        case .mono: return (0, 0.15, -1, 0, 0)
        case .vintage: return (0.03, -0.1, 0, 0, 0.7)
        case .fade: return (0.06, -0.3, -0.25, 0, 0)
        case .drama: return (-0.04, 0.4, -0.2, 0, 0)
        }
    }
}

/// One 4x4 color matrix (column-major, same numbers as the Android app) so the GPU does the whole
/// look in a single pass. Applied to (r, g, b, 1).
enum ColorMath {
    typealias M = [Float]

    static func identity() -> M {
        [1, 0, 0, 0,
         0, 1, 0, 0,
         0, 0, 1, 0,
         0, 0, 0, 1]
    }

    /// out = a * b (apply b first, then a).
    static func multiply(_ a: M, _ b: M) -> M {
        var out = M(repeating: 0, count: 16)
        for col in 0..<4 {
            for row in 0..<4 {
                var sum: Float = 0
                for k in 0..<4 { sum += a[k * 4 + row] * b[col * 4 + k] }
                out[col * 4 + row] = sum
            }
        }
        return out
    }

    private static func brightness(_ b: Float) -> M {
        var m = identity()
        m[12] = b; m[13] = b; m[14] = b
        return m
    }

    private static func contrast(_ c: Float) -> M {
        let off = 0.5 * (1 - c)
        return [c, 0, 0, 0, 0, c, 0, 0, 0, 0, c, 0, off, off, off, 1]
    }

    private static func saturation(_ s: Float) -> M {
        let lr = 0.2126 * (1 - s)
        let lg = 0.7152 * (1 - s)
        let lb = 0.0722 * (1 - s)
        return [lr + s, lr, lr, 0,
                lg, lg + s, lg, 0,
                lb, lb, lb + s, 0,
                0, 0, 0, 1]
    }

    private static func warmth(_ w: Float) -> M {
        var m = identity()
        m[0] = 1 + 0.12 * w
        m[10] = 1 - 0.12 * w
        return m
    }

    private static func sepia(_ amount: Float) -> M {
        let s: M = [0.393, 0.349, 0.272, 0,
                    0.769, 0.686, 0.534, 0,
                    0.189, 0.168, 0.131, 0,
                    0, 0, 0, 1]
        let id = identity()
        return (0..<16).map { id[$0] + (s[$0] - id[$0]) * amount }
    }

    /// Full look for a clip.
    static func forSettings(_ c: ColorSettings) -> M {
        if c.isIdentity { return identity() }
        let p = c.preset.values
        let k = c.strength
        let b = p.b * k + c.brightness * 0.25
        let con = 1 + p.c * k + c.contrast * 0.5
        let sat = 1 + p.s * k + c.saturation
        let warm = p.w * k + c.warmth
        var m = sepia(p.sepia * k)
        m = multiply(saturation(max(0, sat)), m)
        m = multiply(warmth(warm), m)
        m = multiply(contrast(max(0, con)), m)
        m = multiply(brightness(b), m)
        return m
    }

    /// Fade the result toward black (or white). factor 1 = no fade, 0 = all black/white.
    static func withFade(_ m: M, factor: Float, toWhite: Bool) -> M {
        if factor >= 1 { return m }
        let f = factor.clamped(0, 1)
        var out = m
        for col in 0..<4 { for row in 0..<3 { out[col * 4 + row] *= f } }
        if toWhite { for row in 0..<3 { out[12 + row] += 1 - f } }
        return out
    }

    /// Apply to one color (for tests).
    static func apply(_ m: M, _ r: Float, _ g: Float, _ b: Float) -> (Float, Float, Float) {
        (m[0] * r + m[4] * g + m[8] * b + m[12],
         m[1] * r + m[5] * g + m[9] * b + m[13],
         m[2] * r + m[6] * g + m[10] * b + m[14])
    }

    /// Run the matrix on an image with Core Image (GPU, Metal). CIColorMatrix wants each output
    /// channel as a row: R = rVector · (r, g, b, a) + bias.r
    static func apply(_ m: M, to image: CIImage) -> CIImage {
        if m == identity() { return image }
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: CGFloat(m[0]), y: CGFloat(m[4]), z: CGFloat(m[8]), w: 0),
            "inputGVector": CIVector(x: CGFloat(m[1]), y: CGFloat(m[5]), z: CGFloat(m[9]), w: 0),
            "inputBVector": CIVector(x: CGFloat(m[2]), y: CGFloat(m[6]), z: CGFloat(m[10]), w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: CGFloat(m[12]), y: CGFloat(m[13]), z: CGFloat(m[14]), w: 0),
        ]).applyingFilter("CIColorClamp")
    }
}
