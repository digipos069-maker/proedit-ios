import Foundation

/// The AI never edits the video itself. It only sends back this plan, and ProEdit's own editor
/// carries it out, so the result is a normal timeline the user can still change by hand.
///
/// JSON the AI is asked for (times are seconds in the original clip):
/// {
///   "summary": "one short sentence",
///   "canvas": "9:16" | "16:9" | "1:1" | "4:5" | "original",
///   "filter": "warm",                 // look for every segment unless a segment says otherwise
///   "transition": "fade",             // between segments unless a segment says otherwise
///   "segments": [ {"clip": 1, "start": 2.0, "end": 5.5, "speed": 1.0,
///                  "filter": "vivid", "transition": "flash", "effect": "zoomIn"} ],
///   "titles": [ {"text": "Bali 2026", "start": 0, "duration": 2.5, "style": "box", "position": "center"} ]
/// }
struct AutoEditPlan {
    struct Segment {
        var clip: Int
        var start: Double?
        var end: Double?
        var speed: Double?
        var filter: String?
        var transition: String?
        var effect: String?
    }

    struct Title {
        var text: String
        var start: Double?
        var duration: Double?
        var style: String?
        var position: String?
    }

    var summary: String?
    var canvas: String?
    var filter: String?
    var transition: String?
    var segments: [Segment] = []
    var titles: [Title] = []

    // MARK: Reading the AI's answer

    /// Reads the answer leniently: it may be wrapped in ``` fences or have text around it,
    /// and numbers may come as strings.
    static func parse(_ text: String) throws -> AutoEditPlan {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close else {
            throw AIError.badPlan("The answer had no JSON in it.")
        }
        let slice = String(text[open...close])
        guard let data = slice.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw AIError.badPlan("The JSON could not be read.")
        }
        var plan = AutoEditPlan()
        plan.summary = str(root["summary"])
        plan.canvas = str(root["canvas"])
        plan.filter = str(root["filter"])
        plan.transition = str(root["transition"])
        for s in root["segments"] as? [[String: Any]] ?? [] {
            guard let clip = num(s["clip"]) else { continue }
            plan.segments.append(Segment(clip: Int(clip), start: num(s["start"]), end: num(s["end"]),
                                         speed: num(s["speed"]), filter: str(s["filter"]),
                                         transition: str(s["transition"]), effect: str(s["effect"])))
        }
        for t in root["titles"] as? [[String: Any]] ?? [] {
            guard let text = str(t["text"])?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
            plan.titles.append(Title(text: text, start: num(t["start"]), duration: num(t["duration"]),
                                     style: str(t["style"]), position: str(t["position"])))
        }
        if plan.segments.isEmpty { throw AIError.badPlan("It did not choose any clips.") }
        return plan
    }

    private static func num(_ v: Any?) -> Double? {
        if let d = v as? Double { return d.isFinite ? d : nil }
        if let i = v as? Int { return Double(i) }
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    private static func str(_ v: Any?) -> String? {
        guard let s = v as? String else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    // MARK: Turning words into ProEdit values

    static func filter(_ name: String?) -> FilterPreset? {
        guard let n = name?.lowercased() else { return nil }
        if let f = FilterPreset(rawValue: n) { return f }
        if let f = FilterPreset.allCases.first(where: { $0.label.lowercased() == n }) { return f }
        switch n {
        case "none", "normal", "no filter": return .original
        case "bw", "black and white", "black & white", "grayscale", "greyscale": return .mono
        case "vibrant", "bright", "pop": return .vivid
        case "cold", "blue": return .cool
        case "retro", "film", "sepia": return .vintage
        case "dramatic", "moody", "cinematic": return .drama
        case "soft", "faded", "matte": return .fade
        case "golden", "sunset": return .warm
        default: return nil
        }
    }

    static func transition(_ name: String?) -> Transition? {
        guard let n = name?.lowercased() else { return nil }
        switch n {
        case "none", "cut", "hard cut": return Transition.none
        case "fade", "fadeblack", "fade_black", "black", "dissolve", "crossfade", "fade to black": return .fadeBlack
        case "flash", "fadewhite", "fade_white", "white", "fade to white": return .fadeWhite
        default: return nil
        }
    }

    static func effect(_ name: String?) -> VideoEffectId? {
        guard let n = name?.lowercased() else { return nil }
        switch n {
        case "none": return VideoEffectId.none
        case "zoomin", "zoom_in", "zoom", "zoom in", "ken burns", "push in": return .zoomIn
        case "shake", "camera shake": return .shake
        default: return nil
        }
    }

    static func canvas(_ name: String?) -> CanvasRatio? {
        guard let n = name?.lowercased().replacingOccurrences(of: " ", with: "") else { return nil }
        switch n {
        case "original", "keep": return .original
        case "9:16", "portrait", "vertical", "tiktok", "reels", "shorts": return .portrait9x16
        case "16:9", "landscape", "horizontal", "youtube": return .landscape16x9
        case "1:1", "square": return .square
        case "4:5": return .portrait4x5
        default: return nil
        }
    }

    static func style(_ name: String?) -> TextStyleId {
        guard let n = name?.lowercased() else { return .shadow }
        if let s = TextStyleId(rawValue: n) { return s }
        return TextStyleId.allCases.first { $0.label.lowercased() == n } ?? .shadow
    }

    // MARK: Applying

    /// Seconds to milliseconds, safe for any number the AI sends (no crash on huge or broken values).
    static func ms(_ seconds: Double) -> Int64 {
        guard seconds.isFinite else { return 0 }
        return Int64((seconds * 1000).clamped(-1_000_000_000, 1_000_000_000))
    }

    /// Builds a new timeline from `base` (the project before auto edit). Clip numbers in the plan
    /// are 1-based positions in `base.clips`. Everything is clamped to what the clip really has,
    /// so a wrong number from the AI can never break the project.
    func apply(to base: Project) throws -> Project {
        let sources = base.clips
        let globalFilter = Self.filter(filter)
        let globalTransition = Self.transition(transition)
        var clips: [Clip] = []

        for seg in segments.prefix(80) {
            guard seg.clip >= 1, seg.clip <= sources.count else { continue }
            let src = sources[seg.clip - 1]
            var c = src
            c.id = newId()
            if src.isImage {
                let wanted = seg.end.map { e in e - (seg.start ?? 0) } ?? Double(src.durationMs) / 1000
                c.startMs = 0
                c.endMs = Self.ms(wanted).clamped(500, imageMaxMs)
                c.speed = 1
            } else {
                let minLen = min(minClipMs, src.sourceDurationMs)
                let s = seg.start.map(Self.ms) ?? src.startMs
                let e = seg.end.map(Self.ms) ?? src.endMs
                c.startMs = s.clamped(0, max(0, src.sourceDurationMs - minLen))
                c.endMs = e.clamped(c.startMs + minLen, src.sourceDurationMs)
                if let sp = seg.speed, sp.isFinite { c.speed = clampSpeed(Float(sp)) }
            }
            if let f = Self.filter(seg.filter) ?? globalFilter { c.color.preset = f }
            c.transitionIn = clips.isEmpty ? Transition.none : (Self.transition(seg.transition) ?? globalTransition ?? Transition.none)
            if let fx = Self.effect(seg.effect) { c.videoEffect = fx }
            clips.append(c)
        }
        if clips.isEmpty { throw AIError.badPlan("The clip numbers did not match your clips.") }

        var p = base
        p.clips = clips
        if let cv = Self.canvas(canvas) { p.canvas = cv }
        p = p.fitOverlaysToVideo()

        for t in titles.prefix(8) {
            let y: Float
            switch t.position?.lowercased() {
            case "top": y = 0.15
            case "center", "middle": y = 0.5
            default: y = 0.8
            }
            let item = TextItem(text: String(t.text.prefix(80)),
                                startMs: Self.ms(t.start ?? 0),
                                durationMs: Self.ms(t.duration ?? 2.5),
                                y: y,
                                size: y == 0.5 ? 0.08 : 0.06,
                                style: Self.style(t.style))
            p = p.addText(item)
        }
        return p
    }
}
