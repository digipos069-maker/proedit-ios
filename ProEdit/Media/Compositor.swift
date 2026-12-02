import AVFoundation
import CoreImage
import Metal
import UIKit
import Vision

/// Shared state for one built composition. The preview changes `project` live (colors, rotation,
/// flip, transitions) without rebuilding anything; the next frame picks it up.
final class RenderContext: @unchecked Sendable {
    private let lock = NSLock()
    private var _project: Project
    let renderSize: CGSize
    /// Export draws titles and stickers into the frames. The preview draws them as views on top.
    let drawTexts: Bool
    /// Photos used by the project, already decoded and upright.
    let photos: [String: CIImage]

    private var textKey: String?
    private var textImage: CIImage?

    init(project: Project, renderSize: CGSize, drawTexts: Bool, photos: [String: CIImage]) {
        _project = project
        self.renderSize = renderSize
        self.drawTexts = drawTexts
        self.photos = photos
    }

    var project: Project {
        get { lock.lock(); defer { lock.unlock() }; return _project }
        set { lock.lock(); _project = newValue; lock.unlock() }
    }

    /// Titles and stickers showing at a moment, as one picture the size of the frame.
    func textOverlay(project: Project, atMs ms: Int64) -> CIImage? {
        let items = project.texts(at: ms)
        if items.isEmpty { return nil }
        // While a caption animates, each frame looks different, so the time is part of the key.
        let animating = items.contains { $0.isAnimating(atMs: ms) }
        let key = items.map { "\($0.id)|\($0.text)|\($0.x)|\($0.y)|\($0.size)|\($0.style.rawValue)|\($0.colorArgb)|\($0.animation.rawValue)" }.joined(separator: ";")
            + (animating ? "@\(ms)" : "")
        lock.lock()
        if key == textKey, let img = textImage { lock.unlock(); return img }
        lock.unlock()
        guard let cg = TextRenderer.renderFrame(items, size: renderSize, atMs: ms) else { return nil }
        let img = CIImage(cgImage: cg)
        lock.lock(); textKey = key; textImage = img; lock.unlock()
        return img
    }
}

/// One instruction per clip on the timeline.
final class ClipInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

    let clipId: String
    let trackID: CMPersistentTrackID
    /// The source file's own rotation (phones film sideways and store a turn).
    let sourceOrientation: CGImagePropertyOrientation
    let context: RenderContext

    init(timeRange: CMTimeRange, clipId: String, trackID: CMPersistentTrackID?, sourceTransform: CGAffineTransform, context: RenderContext) {
        self.timeRange = timeRange
        self.clipId = clipId
        self.trackID = trackID ?? kCMPersistentTrackID_Invalid
        self.requiredSourceTrackIDs = trackID.map { [NSNumber(value: $0)] } ?? []
        self.sourceOrientation = Self.orientation(of: sourceTransform)
        self.context = context
    }

    static func orientation(of t: CGAffineTransform) -> CGImagePropertyOrientation {
        switch (t.a.rounded(), t.b.rounded(), t.c.rounded(), t.d.rounded()) {
        case (0, 1, -1, 0): return .right
        case (0, -1, 1, 0): return .left
        case (-1, 0, 0, -1): return .down
        case (-1, 0, 0, 1): return .upMirrored
        default: return .up
        }
    }
}

/// Draws every frame on the GPU with Core Image (Metal): upright source, user rotation and flip,
/// color look, transition fade, fit into the canvas, and (for export) titles and stickers.
/// The same code runs for the preview and for export, so what you see is what you save.
final class ProCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    static let ciContext: CIContext = {
        // Work on the same (gamma) numbers as the Android app, so the looks match.
        let options: [CIContextOption: Any] = [
            .cacheIntermediates: false,
            .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: options)
        }
        return CIContext(options: options)
    }()

    private let queue = DispatchQueue(label: "ProCompositor", qos: .userInteractive)
    private var cancelled = false

    // Xcode 16 (Swift 6 compiler) uses `any Sendable` here, Xcode 15 uses `Any`. Both work.
    #if compiler(>=6.0)
    typealias Attributes = [String: any Sendable]
    #else
    typealias Attributes = [String: Any]
    #endif

    let sourcePixelBufferAttributes: Attributes? = [
        kCVPixelBufferPixelFormatTypeKey as String: [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_32BGRA,
        ],
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]

    let requiredPixelBufferAttributesForRenderContext: Attributes = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferMetalCompatibilityKey as String: true,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
    ]

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async {
            if self.cancelled {
                request.finishCancelledRequest()
                return
            }
            guard let out = request.renderContext.newPixelBuffer() else {
                request.finish(with: NSError(domain: "ProEdit", code: 1, userInfo: [NSLocalizedDescriptionKey: "No frame buffer"]))
                return
            }
            let image = self.compose(request)
            let size = request.renderContext.size
            Self.ciContext.render(image, to: out, bounds: CGRect(origin: .zero, size: size), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            request.finish(withComposedVideoFrame: out)
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        cancelled = true
        queue.async(flags: .barrier) { self.cancelled = false }
    }

    private func compose(_ request: AVAsynchronousVideoCompositionRequest) -> CIImage {
        let size = request.renderContext.size
        let frame = CGRect(origin: .zero, size: size)
        let black = CIImage(color: .black).cropped(to: frame)
        guard let instr = request.videoCompositionInstruction as? ClipInstruction else { return black }
        let ctx = instr.context
        let project = ctx.project
        guard let clip = project.clips.first(where: { $0.id == instr.clipId }) else { return black }
        let ms = Int64((request.compositionTime.seconds * 1000).rounded())

        var picture: CIImage?
        if clip.isImage {
            picture = ctx.photos[clip.uri]
        } else if instr.trackID != kCMPersistentTrackID_Invalid, let buffer = request.sourceFrame(byTrackID: instr.trackID) {
            picture = Self.upright(CIImage(cvPixelBuffer: buffer), instr.sourceOrientation)
        }
        guard var img = picture else { return black }

        // User rotation (clockwise) and mirror.
        switch clip.rotation {
        case 90: img = Self.upright(img, .right)
        case 180: img = Self.upright(img, .down)
        case 270: img = Self.upright(img, .left)
        default: break
        }
        if clip.flipH { img = Self.upright(img, .upMirrored) }

        // Body effects: find the person, then change only the background.
        if clip.bodyEffect != .none, clip.effectStrength > 0 {
            img = BodyEffects.apply(clip.bodyEffect, strength: clip.effectStrength, to: img, quality: ctx.drawTexts ? .balanced : .fast)
        }

        // Color look and transition fade, as one matrix.
        let fade = project.transitionFade(ms)
        let matrix = ColorMath.withFade(ColorMath.forSettings(clip.color), factor: fade.factor, toWhite: fade.white)
        img = ColorMath.apply(matrix, to: img)

        // Fit inside the canvas (black bars where the shapes differ).
        let e = img.extent
        if e.width > 0 && e.height > 0 {
            let scale = min(size.width / e.width, size.height / e.height)
            let w = e.width * scale, h = e.height * scale
            img = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let moved = img.extent
            img = img.transformed(by: CGAffineTransform(translationX: (size.width - w) / 2 - moved.minX, y: (size.height - h) / 2 - moved.minY))
        }
        // Video effects (zoom in, shake) move the fitted picture inside the frame.
        if clip.videoEffect != .none {
            let inClip = Int64(((request.compositionTime - instr.timeRange.start).seconds * 1000).rounded())
            let t = EffectMath.transform(clip.videoEffect, strength: clip.effectStrength, timeMs: inClip, durationMs: clip.durationMs)
            if !t.isIdentity {
                let cx = size.width / 2, cy = size.height / 2
                // Core Image's y axis points up, so "down" and "clockwise" flip sign.
                let m = CGAffineTransform(translationX: -cx, y: -cy)
                    .concatenating(CGAffineTransform(scaleX: CGFloat(t.scale), y: CGFloat(t.scale)))
                    .concatenating(CGAffineTransform(rotationAngle: -CGFloat(t.rotationDeg) * .pi / 180))
                    .concatenating(CGAffineTransform(translationX: cx + CGFloat(t.translateX) * size.width,
                                                     y: cy - CGFloat(t.translateY) * size.height))
                img = img.transformed(by: m)
            }
        }
        var result = img.composited(over: black)

        if ctx.drawTexts, let overlay = ctx.textOverlay(project: project, atMs: ms) {
            result = overlay.composited(over: result)
        }
        return result.cropped(to: frame)
    }

    /// Turn an image and move it back to (0, 0).
    static func upright(_ image: CIImage, _ o: CGImagePropertyOrientation) -> CIImage {
        if o == .up { return image }
        let turned = image.oriented(o)
        return turned.transformed(by: CGAffineTransform(translationX: -turned.extent.minX, y: -turned.extent.minY))
    }
}

/// Background blur and color pop. Apple's Vision finds the person in each frame and gives a
/// soft mask; the person stays as they are and only the background changes.
enum BodyEffects {
    private static let lock = NSLock()
    private static var requests: [VNGeneratePersonSegmentationRequest.QualityLevel: VNGeneratePersonSegmentationRequest] = [:]

    static func mask(for image: CIImage, quality: VNGeneratePersonSegmentationRequest.QualityLevel) -> CIImage? {
        lock.lock(); defer { lock.unlock() }
        let req: VNGeneratePersonSegmentationRequest
        if let r = requests[quality] {
            req = r
        } else {
            req = VNGeneratePersonSegmentationRequest()
            req.qualityLevel = quality
            req.outputPixelFormat = kCVPixelFormatType_OneComponent8
            requests[quality] = req
        }
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        guard (try? handler.perform([req])) != nil, let buffer = req.results?.first?.pixelBuffer else { return nil }
        let m = CIImage(cvPixelBuffer: buffer)
        let e = image.extent
        return m.transformed(by: CGAffineTransform(scaleX: e.width / m.extent.width, y: e.height / m.extent.height))
            .transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
    }

    static func apply(_ effect: BodyEffectId, strength: Float, to image: CIImage,
                      quality: VNGeneratePersonSegmentationRequest.QualityLevel) -> CIImage {
        guard effect != .none, let mask = mask(for: image, quality: quality) else { return image }
        let s = CGFloat(strength.clamped(0, 1))
        let e = image.extent
        let background: CIImage
        switch effect {
        case .none:
            return image
        case .backgroundBlur:
            // Blur size follows the picture size, so preview and export look the same.
            let radius = max(e.width, e.height) * 0.025 * s
            background = image.clampedToExtent().applyingGaussianBlur(sigma: Double(radius)).cropped(to: e)
        case .colorPop:
            background = image.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1 - s])
        case .mosaicBg:
            let scale = max(4, max(e.width, e.height) * 0.03 * s)
            background = image.clampedToExtent()
                .applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: scale])
                .cropped(to: e)
        case .neonOutline:
            let strokeRadius = max(2, max(e.width, e.height) * 0.012 * s)
            let dilated = mask.clampedToExtent()
                .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: strokeRadius])
                .cropped(to: e)
            let outline = dilated.applyingFilter("CISubtractBlendMode", parameters: [kCIInputBackgroundImageKey: mask])
            let glow = outline.clampedToExtent().applyingGaussianBlur(sigma: Double(strokeRadius * 0.8)).cropped(to: e)
            let combinedOutline = glow.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: outline])
            // Tint the outline cyan-pink neon and additively blend over the frame.
            let neon = combinedOutline.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.2, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0.95, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 1.0, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: min(1.0, s * 1.4), y: 0, z: 0, w: 0),
            ])
            return neon.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: image]).cropped(to: e)
        case .clone:
            let clear = CIImage(color: .clear).cropped(to: e)
            let person = image.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: clear,
                kCIInputMaskImageKey: mask,
            ])
            let ghost = person.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.65 * s),
            ])
            let shift = e.width * 0.14 * s
            let left = ghost.transformed(by: CGAffineTransform(translationX: -shift, y: 0))
            let right = ghost.transformed(by: CGAffineTransform(translationX: shift, y: 0))
            let withGhosts = left
                .composited(over: right)
                .composited(over: image)
            return person.composited(over: withGhosts).cropped(to: e)
        }
        return image.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: background,
            kCIInputMaskImageKey: mask,
        ]).cropped(to: e)
    }
}
