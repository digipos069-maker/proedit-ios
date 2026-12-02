import CoreGraphics
import Foundation

// The project model. It is the same "edit list" idea as the Android app: clips only point at the
// original files and store which part to use and how to show it. Originals are never changed.
// Times are whole milliseconds (Int64), like on Android.

/// Shortest clip we allow after a trim or split, so clips stay easy to grab on the timeline.
let minClipMs: Int64 = 300
/// Length of a transition between two clips (half on each side of the cut).
let transitionMs: Int64 = 600
/// Photos start at 3 seconds and can be made up to a minute long.
let imageDefaultMs: Int64 = 3_000
let imageMaxMs: Int64 = 60_000

func newId() -> String { UUID().uuidString }

/// Shape of the finished video.
enum CanvasRatio: String, Codable, CaseIterable, Identifiable {
    case original, portrait9x16, landscape16x9, square, portrait4x5

    var id: String { rawValue }

    var label: String {
        switch self {
        case .original: return "Original"
        case .portrait9x16: return "9:16"
        case .landscape16x9: return "16:9"
        case .square: return "1:1"
        case .portrait4x5: return "4:5"
        }
    }

    /// Width and height parts (0, 0 for Original).
    var parts: (w: Int, h: Int) {
        switch self {
        case .original: return (0, 0)
        case .portrait9x16: return (9, 16)
        case .landscape16x9: return (16, 9)
        case .square: return (1, 1)
        case .portrait4x5: return (4, 5)
        }
    }
}

enum Transition: String, Codable, CaseIterable, Identifiable {
    case none, fadeBlack, fadeWhite
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "None"
        case .fadeBlack: return "Fade"
        case .fadeWhite: return "Flash"
        }
    }
}

/// Moving-camera looks, worked out from time alone (see EffectMath).
enum VideoEffectId: String, Codable, CaseIterable, Identifiable {
    case none, zoomIn, shake
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "None"
        case .zoomIn: return "Zoom in"
        case .shake: return "Shake"
        }
    }
    var icon: String {
        switch self {
        case .none: return "circle.slash"
        case .zoomIn: return "plus.magnifyingglass"
        case .shake: return "waveform.path"
        }
    }
}

/// Looks that follow the person in the video (the person is found in each frame with Vision).
enum BodyEffectId: String, Codable, CaseIterable, Identifiable {
    case none, backgroundBlur, colorPop, neonOutline, clone, mosaicBg
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "None"
        case .backgroundBlur: return "Background blur"
        case .colorPop: return "Color pop"
        case .neonOutline: return "Neon outline"
        case .clone: return "Clone"
        case .mosaicBg: return "Mosaic bg"
        }
    }
    var icon: String {
        switch self {
        case .none: return "circle.slash"
        case .backgroundBlur: return "person.and.background.dotted"
        case .colorPop: return "person.crop.rectangle.fill"
        case .neonOutline: return "sparkles"
        case .clone: return "person.2.fill"
        case .mosaicBg: return "square.grid.3x3.fill"
        }
    }
}

/// Color look of a clip: a filter preset plus manual adjustments. All run as one GPU color matrix.
struct ColorSettings: Codable, Equatable, Hashable {
    var preset: FilterPreset = .original
    /// 0...1, how much of the preset to use.
    var strength: Float = 0.8
    /// Manual adjustments, each -1...1.
    var brightness: Float = 0
    var contrast: Float = 0
    var saturation: Float = 0
    var warmth: Float = 0

    var isIdentity: Bool {
        (preset == .original || strength == 0) && brightness == 0 && contrast == 0 && saturation == 0 && warmth == 0
    }
}

/// One piece of a source video or a photo.
struct Clip: Codable, Equatable, Identifiable {
    var id: String = newId()
    /// Where the media is: "ph://<Photos local id>" or "file://<name in the app's media folder>".
    var uri: String
    var sourceDurationMs: Int64
    var startMs: Int64 = 0
    var endMs: Int64
    /// Display size, already upright. 0 when unknown.
    var width: Int = 0
    var height: Int = 0
    /// 0.25 ... 4. Sound keeps its pitch.
    var speed: Float = 1
    /// 0 ... 2 (0 = muted, 1 = normal, 2 = twice as loud).
    var volume: Float = 1
    var color = ColorSettings()
    /// Extra rotation chosen by the user: 0, 90, 180, 270 (clockwise).
    var rotation: Int = 0
    var flipH: Bool = false
    /// Transition between the previous clip and this one.
    var transitionIn: Transition = .none
    /// A photo shown for durationMs. Its "source" is imageMaxMs long so it can be made longer.
    var isImage: Bool = false
    /// Moving-camera look (zoom in, shake).
    var videoEffect: VideoEffectId = .none
    /// Look that follows the person (background blur, color pop).
    var bodyEffect: BodyEffectId = .none
    /// 0...1, shared by the clip's video and body effect.
    var effectStrength: Float = 0.7

    var hasEffect: Bool { videoEffect != .none || bodyEffect != .none }

    init(id: String = newId(), uri: String, sourceDurationMs: Int64, startMs: Int64 = 0, endMs: Int64? = nil,
         width: Int = 0, height: Int = 0, isImage: Bool = false) {
        self.id = id
        self.uri = uri
        self.sourceDurationMs = sourceDurationMs
        self.startMs = startMs
        self.endMs = endMs ?? sourceDurationMs
        self.width = width
        self.height = height
        self.isImage = isImage
    }

    /// Source time used.
    var sourceSpanMs: Int64 { max(0, endMs - startMs) }
    /// Time on the timeline (after speed).
    var durationMs: Int64 { Int64((Double(sourceSpanMs) / Double(speed)).rounded()) }
    /// Shape after the user's rotation.
    var shownWidth: Int { rotation % 180 == 0 ? width : height }
    var shownHeight: Int { rotation % 180 == 0 ? height : width }

    /// Timeline offset inside this clip -> time in the source file.
    func sourceTime(at offsetMs: Int64) -> Int64 { startMs + Int64((Double(offsetMs) * Double(speed)).rounded()) }
}

enum TextStyleId: String, Codable, CaseIterable, Identifiable {
    case shadow, box, outline, highlight, glow
    var id: String { rawValue }
    var label: String {
        switch self {
        case .shadow: return "Simple"
        case .box: return "Box"
        case .outline: return "Outline"
        case .highlight: return "Highlight"
        case .glow: return "Glow"
        }
    }
}

/// How a title comes in and goes out (used by auto edit captions; same in preview and export).
enum TextAnimation: String, Codable, CaseIterable, Identifiable {
    case none, fade, pop, slideUp
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "None"
        case .fade: return "Fade"
        case .pop: return "Pop"
        case .slideUp: return "Slide up"
        }
    }
}

/// A title, caption or sticker on top of the video, placed on the timeline.
struct TextItem: Codable, Equatable, Identifiable {
    var id: String = newId()
    var text: String
    var startMs: Int64
    var durationMs: Int64 = 3_000
    /// Center of the text, 0...1 of the frame width / height.
    var x: Float = 0.5
    var y: Float = 0.8
    /// Text height as a part of the frame height.
    var size: Float = 0.06
    var style: TextStyleId = .shadow
    /// 0xAARRGGBB, like Android.
    var colorArgb: UInt32 = 0xFFFF_FFFF
    var isSticker: Bool = false
    var animation: TextAnimation = .none

    var endMs: Int64 { startMs + durationMs }

    /// Look of the animation at a moment on the timeline: see-through amount, size and a small
    /// move up (part of the frame height). Coming in takes 250 ms, going out 180 ms.
    func animationState(atMs ms: Int64) -> (alpha: Float, scale: Float, rise: Float) {
        if animation == .none { return (1, 1, 0) }
        let inMs: Float = 250, outMs: Float = 180
        let t = Float(ms - startMs), left = Float(endMs - ms)
        let a = min(1, max(0, t / inMs))
        let ease = 1 - (1 - a) * (1 - a) * (1 - a) // ease out
        let out = min(1, max(0, left / outMs))
        switch animation {
        case .none: return (1, 1, 0)
        case .fade: return (ease * out, 1, 0)
        case .pop:
            // Starts small, grows a little past full size, then settles.
            let scale = 1 + 0.12 * sin(a * Float.pi) - 0.35 * (1 - ease)
            return (min(1, a * 2) * out, scale, 0)
        case .slideUp: return (ease * out, 1, (1 - ease) * 0.04)
        }
    }

    func isAnimating(atMs ms: Int64) -> Bool {
        animation != .none && (ms - startMs < 260 || endMs - ms < 190)
    }
}

enum AudioKind: String, Codable { case music, voice }

/// Music or a voice recording, placed on the timeline under the video.
struct AudioTrack: Codable, Equatable, Identifiable {
    var id: String = newId()
    /// "file://<name in the app's media folder>".
    var uri: String
    var name: String
    var kind: AudioKind = .music
    var sourceDurationMs: Int64
    /// Part of the file used.
    var startMs: Int64 = 0
    var endMs: Int64
    /// Where it starts on the timeline.
    var offsetMs: Int64 = 0
    var volume: Float = 1
    var fadeInMs: Int64 = 0
    var fadeOutMs: Int64 = 0

    init(id: String = newId(), uri: String, name: String, kind: AudioKind = .music, sourceDurationMs: Int64,
         startMs: Int64 = 0, endMs: Int64? = nil, offsetMs: Int64 = 0, volume: Float = 1,
         fadeInMs: Int64 = 0, fadeOutMs: Int64 = 0) {
        self.id = id
        self.uri = uri
        self.name = name
        self.kind = kind
        self.sourceDurationMs = sourceDurationMs
        self.startMs = startMs
        self.endMs = endMs ?? sourceDurationMs
        self.offsetMs = offsetMs
        self.volume = volume
        self.fadeInMs = fadeInMs
        self.fadeOutMs = fadeOutMs
    }

    var durationMs: Int64 { max(0, endMs - startMs) }
    var timelineEndMs: Int64 { offsetMs + durationMs }
}

/// The project file: a small edit list saved as JSON.
struct Project: Codable, Equatable, Identifiable {
    var id: String = newId()
    var name: String
    var clips: [Clip] = []
    var texts: [TextItem] = []
    var audio: [AudioTrack] = []
    var canvas: CanvasRatio = .original
    var createdAt: Int64 = nowMs()
    var updatedAt: Int64 = nowMs()
    var version: Int = 2

    var durationMs: Int64 { clips.totalDurationMs }

    func indexOf(_ clipId: String?) -> Int? {
        guard let clipId else { return nil }
        return clips.firstIndex { $0.id == clipId }
    }

    func clipStartMs(_ index: Int) -> Int64 { clips.prefix(index).reduce(0) { $0 + $1.durationMs } }

    func locate(_ globalMs: Int64) -> ClipPosition? { clips.locate(globalMs) }

    /// Width / height of the finished video.
    func canvasAspect() -> CGFloat {
        if canvas != .original { return CGFloat(canvas.parts.w) / CGFloat(canvas.parts.h) }
        guard let first = clips.first, first.shownWidth > 0, first.shownHeight > 0 else { return 16.0 / 9.0 }
        return CGFloat(first.shownWidth) / CGFloat(first.shownHeight)
    }
}

func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

/// A point on the timeline: clip number `index`, `offsetMs` into that clip (timeline time).
struct ClipPosition: Equatable {
    let index: Int
    let offsetMs: Int64
}

extension Array where Element == Clip {
    var totalDurationMs: Int64 { reduce(0) { $0 + $1.durationMs } }

    func locate(_ globalMs: Int64) -> ClipPosition? {
        if isEmpty { return nil }
        var acc: Int64 = 0
        for i in indices {
            let clip = self[i]
            if globalMs < acc + clip.durationMs || i == count - 1 {
                return ClipPosition(index: i, offsetMs: (globalMs - acc).clamped(0, clip.durationMs))
            }
            acc += clip.durationMs
        }
        return nil
    }
}

/// Even-numbered output size: the short side is `shortSide`, the shape is the canvas.
func outputSize(aspect: CGFloat, shortSide: Int) -> CGSize {
    func even(_ v: CGFloat) -> Int { Int((v / 2).rounded()) * 2 }
    if aspect >= 1 { return CGSize(width: even(CGFloat(shortSide) * aspect), height: shortSide) }
    return CGSize(width: shortSide, height: even(CGFloat(shortSide) / aspect))
}

extension Project {
    /// How bright the picture is at a moment, for transitions: 1 = normal, 0 = fully faded.
    /// Also says whether it fades to white.
    func transitionFade(_ globalMs: Int64) -> (factor: Float, white: Bool) {
        guard let pos = locate(globalMs) else { return (1, false) }
        let clip = clips[pos.index]
        let half = transitionMs / 2
        if clip.transitionIn != .none && pos.index > 0 {
            let len = Swift.max(1, Swift.min(half, clip.durationMs / 2))
            if pos.offsetMs < len { return (Float(pos.offsetMs) / Float(len), clip.transitionIn == .fadeWhite) }
        }
        if pos.index + 1 < clips.count {
            let next = clips[pos.index + 1]
            if next.transitionIn != .none {
                let len = Swift.max(1, Swift.min(half, clip.durationMs / 2))
                let left = clip.durationMs - pos.offsetMs
                if left < len { return (Float(left) / Float(len), next.transitionIn == .fadeWhite) }
            }
        }
        return (1, false)
    }
}

/// Simple lane packing: items that overlap in time go to different rows. Returns a lane per item.
func packLanes<T>(_ items: [T], start: (T) -> Int64, end: (T) -> Int64) -> [Int] {
    var laneEnds: [Int64] = []
    var lanes = [Int](repeating: 0, count: items.count)
    for i in items.indices.sorted(by: { start(items[$0]) < start(items[$1]) }) {
        let s = start(items[i])
        if let lane = laneEnds.firstIndex(where: { $0 <= s }) {
            laneEnds[lane] = end(items[i])
            lanes[i] = lane
        } else {
            laneEnds.append(end(items[i]))
            lanes[i] = laneEnds.count - 1
        }
    }
    return lanes
}

extension Comparable {
    func clamped(_ lo: Self, _ hi: Self) -> Self { Swift.min(Swift.max(self, lo), hi) }
}

// MARK: - Loading

// Tolerant loading: a field missing from an older project file gets its default value, so
// projects saved by an older version of the app keep opening after new features are added.
// (Written in extensions so the structs keep their memberwise initializers.)

private extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, _ fallback: @autoclosure () -> T) -> T {
        if let v = try? decodeIfPresent(T.self, forKey: key) { return v }
        return fallback()
    }
}

extension ColorSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ColorSettings()
        preset = c.value(.preset, d.preset)
        strength = c.value(.strength, d.strength)
        brightness = c.value(.brightness, d.brightness)
        contrast = c.value(.contrast, d.contrast)
        saturation = c.value(.saturation, d.saturation)
        warmth = c.value(.warmth, d.warmth)
    }
}

extension Clip {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, newId())
        uri = try c.decode(String.self, forKey: .uri)
        sourceDurationMs = try c.decode(Int64.self, forKey: .sourceDurationMs)
        startMs = c.value(.startMs, 0)
        endMs = c.value(.endMs, sourceDurationMs)
        width = c.value(.width, 0)
        height = c.value(.height, 0)
        speed = c.value(.speed, 1)
        volume = c.value(.volume, 1)
        color = c.value(.color, ColorSettings())
        rotation = c.value(.rotation, 0)
        flipH = c.value(.flipH, false)
        transitionIn = c.value(.transitionIn, Transition.none)
        isImage = c.value(.isImage, false)
        videoEffect = c.value(.videoEffect, VideoEffectId.none)
        bodyEffect = c.value(.bodyEffect, BodyEffectId.none)
        effectStrength = c.value(.effectStrength, 0.7)
    }
}

extension TextItem {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, newId())
        text = c.value(.text, "")
        startMs = c.value(.startMs, 0)
        durationMs = c.value(.durationMs, 3_000)
        x = c.value(.x, 0.5)
        y = c.value(.y, 0.8)
        size = c.value(.size, 0.06)
        style = c.value(.style, .shadow)
        colorArgb = c.value(.colorArgb, 0xFFFF_FFFF)
        isSticker = c.value(.isSticker, false)
        animation = c.value(.animation, TextAnimation.none)
    }
}

extension AudioTrack {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, newId())
        uri = try c.decode(String.self, forKey: .uri)
        name = c.value(.name, "Sound")
        kind = c.value(.kind, .music)
        sourceDurationMs = try c.decode(Int64.self, forKey: .sourceDurationMs)
        startMs = c.value(.startMs, 0)
        endMs = c.value(.endMs, sourceDurationMs)
        offsetMs = c.value(.offsetMs, 0)
        volume = c.value(.volume, 1)
        fadeInMs = c.value(.fadeInMs, 0)
        fadeOutMs = c.value(.fadeOutMs, 0)
    }
}

extension Project {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, newId())
        name = c.value(.name, "Video")
        clips = c.value(.clips, [])
        texts = c.value(.texts, [])
        audio = c.value(.audio, [])
        canvas = c.value(.canvas, .original)
        createdAt = c.value(.createdAt, nowMs())
        updatedAt = c.value(.updatedAt, createdAt)
        version = c.value(.version, 2)
    }
}
