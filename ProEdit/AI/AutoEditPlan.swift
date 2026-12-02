import Foundation

/// The AI never edits the video itself. It only sends back this plan, and ProEdit's own editor
/// carries it out with its pro styles, so the result is a normal timeline the user can still change.
///
/// JSON the AI is asked for (times are seconds in the original clip):
/// {
///   "summary": "one short sentence",
///   "canvas": "9:16" | "16:9" | "1:1" | "4:5" | "original",
///   "grade": "clean" | "warm" | "cinematic" | "moody" | "vivid" | "vintage" | "bw" | "dreamy",
///   "transition": "none" | "fade" | "flash",
///   "beatSync": true,
///   "captions": true, "captionStyle": "box",
///   "segments": [ {"clip": 1, "start": 2.0, "end": 5.5, "speed": 1.0, "ramp": "none" | "slowmo" | "speedup",
///                  "transition": "flash", "effect": "none" | "zoomIn" | "shake", "grade": "optional"} ],
///   "titles": [ {"text": "Bali 2026", "start": 0, "duration": 2.5, "style": "box",
///                "position": "center", "animation": "pop"} ]
/// }
struct AutoEditPlan {
    struct Segment {
        var clip: Int
        var start: Double?
        var end: Double?
        var speed: Double?
        var ramp: String?
        var transition: String?
        var effect: String?
        var grade: String?
    }

    struct Title {
        var text: String
        var start: Double?
        var duration: Double?
        var style: String?
        var position: String?
        var animation: String?
    }

    var summary: String?
    var canvas: String?
    var grade: String?
    var transition: String?
    var beatSync = true
    var captions = false
    var captionStyle: String?
    var segments: [Segment] = []
    var titles: [Title] = []

    // MARK: Reading the AI's answer

    /// Reads the answer leniently: it may be wrapped in ``` fences or have text around it,
    /// and numbers may come as strings.
    static func parse(_ text: String) throws -> AutoEditPlan {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close else {
            throw AIError.badPlan("The answer had no JSON in it.")
        }
        guard let data = String(text[open...close]).data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw AIError.badPlan("The JSON could not be read.")
        }
        return try parse(root)
    }

    static func parse(_ root: [String: Any]) throws -> AutoEditPlan {
        var plan = AutoEditPlan()
        plan.summary = str(root["summary"])
        plan.canvas = str(root["canvas"])
        plan.grade = str(root["grade"]) ?? str(root["filter"])
        plan.transition = str(root["transition"])
        plan.beatSync = bool(root["beatSync"]) ?? true
        plan.captions = bool(root["captions"]) ?? false
        plan.captionStyle = str(root["captionStyle"])
        for s in root["segments"] as? [[String: Any]] ?? [] {
            guard let clip = num(s["clip"]) else { continue }
            plan.segments.append(Segment(clip: Int(clip), start: num(s["start"]), end: num(s["end"]),
                                         speed: num(s["speed"]), ramp: str(s["ramp"]),
                                         transition: str(s["transition"]), effect: str(s["effect"]),
                                         grade: str(s["grade"]) ?? str(s["filter"])))
        }
        for t in root["titles"] as? [[String: Any]] ?? [] {
            guard let text = str(t["text"]), !text.isEmpty else { continue }
            plan.titles.append(Title(text: text, start: num(t["start"]), duration: num(t["duration"]),
                                     style: str(t["style"]), position: str(t["position"]), animation: str(t["animation"])))
        }
        if plan.segments.isEmpty { throw AIError.badPlan("It did not choose any clips.") }
        return plan
    }

    private static func num(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue.isFinite ? n.doubleValue : nil }
        if let s = v as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    private static func bool(_ v: Any?) -> Bool? {
        if let b = v as? Bool { return b }
        if let s = v as? String { return ["true", "yes", "1"].contains(s.lowercased()) }
        return nil
    }

    private static func str(_ v: Any?) -> String? {
        guard let s = v as? String else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    // MARK: Pro looks

    /// A color grade: a filter plus fine adjustments, like a colorist would set them.
    static func grade(_ name: String?) -> ColorSettings? {
        guard let n = name?.lowercased().replacingOccurrences(of: " ", with: "_") else { return nil }
        var c = ColorSettings()
        switch n {
        case "original", "none", "natural": return c
        case "clean":
            c.contrast = 0.12; c.saturation = 0.12
        case "warm", "golden", "sunset":
            c.preset = .warm; c.strength = 0.6; c.contrast = 0.1
        case "cinematic", "teal_orange", "film", "movie":
            c.preset = .drama; c.strength = 0.45; c.warmth = 0.18; c.contrast = 0.1
        case "moody", "dark", "drama", "dramatic":
            c.preset = .drama; c.strength = 0.8; c.brightness = -0.04
        case "vivid", "vibrant", "pop", "bright":
            c.preset = .vivid; c.strength = 0.75
        case "vintage", "retro", "sepia":
            c.preset = .vintage; c.strength = 0.65
        case "bw", "mono", "black_and_white", "b&w", "grayscale":
            c.preset = .mono; c.strength = 1; c.contrast = 0.15
        case "dreamy", "soft", "fade", "matte":
            c.preset = .fade; c.strength = 0.55; c.brightness = 0.04
        case "cool", "cold", "blue":
            c.preset = .cool; c.strength = 0.6
        default:
            if let f = FilterPreset(rawValue: n) { c.preset = f; c.strength = 0.7 } else { return nil }
        }
        return c
    }

    static func transition(_ name: String?) -> Transition? {
        guard let n = name?.lowercased() else { return nil }
        switch n {
        case "none", "cut", "hard cut": return Transition.none
        case "fade", "fadeblack", "fade_black", "black", "dissolve", "crossfade": return .fadeBlack
        case "flash", "fadewhite", "fade_white", "white": return .fadeWhite
        default: return nil
        }
    }

    static func effect(_ name: String?) -> VideoEffectId? {
        guard let n = name?.lowercased() else { return nil }
        switch n {
        case "none": return VideoEffectId.none
        case "zoomin", "zoom_in", "zoom", "zoom in", "push in": return .zoomIn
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

    static func animation(_ name: String?) -> TextAnimation {
        switch name?.lowercased().replacingOccurrences(of: " ", with: "") {
        case "none": return .none
        case "fade": return .fade
        case "slideup", "slide", "rise": return .slideUp
        default: return .pop
        }
    }

    /// Seconds to milliseconds, safe for any number the AI sends.
    static func ms(_ seconds: Double) -> Int64 {
        guard seconds.isFinite else { return 0 }
        return Int64((seconds * 1000).clamped(-1_000_000_000, 1_000_000_000))
    }

    // MARK: Applying

    /// Builds the new timeline from `base` (the project before auto edit). Clip numbers in the plan
    /// are 1-based positions in `base.clips`. Everything is clamped to what each clip really has,
    /// so a wrong number from the AI can never break the project.
    func apply(to base: Project, analysis: ProjectAnalysis?) throws -> Project {
        let sources = base.clips
        let globalGrade = Self.grade(grade)
        let globalTransition = Self.transition(transition)
        var clips: [Clip] = []
        /// Index in `clips` where each plan segment begins (ramps make several clips per segment).
        var groupStarts: [Int] = []
        /// Which source clip each new clip came from, for captions.
        var origin: [Int] = []

        for seg in segments.prefix(80) {
            guard seg.clip >= 1, seg.clip <= sources.count else { continue }
            let srcIndex = seg.clip - 1
            let src = sources[srcIndex]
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
                c.speed = 1
                if let sp = seg.speed, sp.isFinite { c.speed = clampSpeed(Float(sp)) }
            }
            // Color: the grade, then even out the light between clips (dark clips a bit brighter).
            if let g = Self.grade(seg.grade) ?? globalGrade { c.color = g }
            if let a = analysis?.clips[safe: srcIndex] {
                c.color.brightness = (c.color.brightness + ((0.45 - a.brightness) * 0.5).clamped(-0.12, 0.18)).clamped(-1, 1)
            }
            c.transitionIn = clips.isEmpty ? Transition.none : (Self.transition(seg.transition) ?? globalTransition ?? Transition.none)
            if let fx = Self.effect(seg.effect) {
                c.videoEffect = fx
                c.effectStrength = fx == .shake ? 0.4 : 0.6
            }
            groupStarts.append(clips.count)
            let parts = Self.ramp(c, kind: seg.ramp)
            clips.append(contentsOf: parts)
            origin.append(contentsOf: Array(repeating: srcIndex, count: parts.count))
        }
        if clips.isEmpty { throw AIError.badPlan("The clip numbers did not match your clips.") }

        if beatSync, let beats = analysis?.music?.beats, beats.count > 4 {
            Self.snapToBeats(&clips, groupStarts: groupStarts, beats: beats)
        }

        var p = base
        p.clips = clips
        if let cv = Self.canvas(canvas) { p.canvas = cv }
        // Auto edit writes new titles and captions; old ones would sit at the wrong times.
        p.texts = []
        p = p.fitOverlaysToVideo()

        for t in titles.prefix(4) {
            let y: Float
            switch t.position?.lowercased() {
            case "top": y = 0.15
            case "center", "middle": y = 0.45
            default: y = 0.78
            }
            let item = TextItem(text: String(t.text.prefix(80)),
                                startMs: Self.ms(t.start ?? 0),
                                durationMs: Self.ms(t.duration ?? 2.5),
                                y: y,
                                size: y == 0.45 ? 0.08 : 0.06,
                                style: Self.style(t.style),
                                animation: Self.animation(t.animation))
            p = p.addText(item)
        }

        if captions, let analysis {
            p = Self.addCaptions(p, origin: origin, analysis: analysis, style: Self.style(captionStyle ?? "box"))
        }
        return p
    }

    /// Speed ramps, made from short pieces at different speeds (no gaps, no transitions between).
    /// slowmo: normal, then slow motion on the key moment, then a little faster.
    /// speedup: normal, then fast through the middle, then normal.
    static func ramp(_ c: Clip, kind: String?) -> [Clip] {
        guard !c.isImage, c.sourceSpanMs >= 1_800 else { return [c] }
        let plan: [(part: Double, speed: Float)]
        switch kind?.lowercased().replacingOccurrences(of: " ", with: "") {
        case "slowmo", "slow", "slowmotion": plan = [(0.4, 1.0), (0.35, 0.45), (0.25, 1.4)]
        case "speedup", "fast", "timelapse": plan = [(0.2, 1.0), (0.6, 2.5), (0.2, 1.0)]
        default: return [c]
        }
        var parts: [Clip] = []
        var at = c.startMs
        for (i, step) in plan.enumerated() {
            var piece = c
            piece.id = newId()
            piece.startMs = at
            piece.endMs = i == plan.count - 1 ? c.endMs : at + Int64(Double(c.sourceSpanMs) * step.part)
            piece.speed = clampSpeed(c.speed * step.speed)
            if i > 0 {
                piece.transitionIn = Transition.none
                piece.videoEffect = VideoEffectId.none
            }
            at = piece.endMs
            parts.append(piece)
        }
        return parts
    }

    /// Moves each cut onto the nearest beat of the music, by trimming or lengthening the last
    /// piece of each segment a little.
    static func snapToBeats(_ clips: inout [Clip], groupStarts: [Int], beats: [Int64]) {
        var t: Int64 = 0
        let ends = groupStarts.dropFirst().map { $0 - 1 } + [clips.count - 1]
        var g = 0
        for i in clips.indices {
            let isGroupEnd = g < ends.count && ends[g] == i
            var c = clips[i]
            if isGroupEnd {
                let wantEnd = t + c.durationMs
                // Nearest beat that keeps the piece at least 0.5 s and changes it by under 40%.
                let candidates = beats.filter { b in
                    b - t >= 500 && abs(b - wantEnd) <= max(250, c.durationMs * 2 / 5)
                }
                if let beat = candidates.min(by: { abs($0 - wantEnd) < abs($1 - wantEnd) }) {
                    let newDur = beat - t
                    if c.isImage {
                        c.endMs = (c.startMs + newDur).clamped(500, imageMaxMs)
                    } else {
                        let srcLen = Int64((Double(newDur) * Double(c.speed)).rounded())
                        let maxEnd = c.sourceDurationMs
                        var end = c.startMs + srcLen
                        if end > maxEnd {
                            // Not enough video after: start a little earlier instead.
                            let shift = end - maxEnd
                            c.startMs = max(0, c.startMs - shift)
                            end = min(maxEnd, c.startMs + srcLen)
                        }
                        c.endMs = max(c.startMs + minClipMs, end)
                    }
                    clips[i] = c
                }
                g += 1
            }
            t += clips[i].durationMs
        }
    }

    /// Animated captions from what people say in the clips, placed where those words now play.
    static func addCaptions(_ project: Project, origin: [Int], analysis: ProjectAnalysis, style: TextStyleId) -> Project {
        var p = project
        var clipStart: Int64 = 0
        var added = 0
        for (i, c) in project.clips.enumerated() {
            defer { clipStart += c.durationMs }
            guard i < origin.count, !c.isImage, c.volume > 0,
                  let lines = analysis.clips[safe: origin[i]]?.speech, !lines.isEmpty else { continue }
            for line in lines where line.endMs > c.startMs && line.startMs < c.endMs {
                let s = max(line.startMs, c.startMs), e = min(line.endMs, c.endMs)
                let start = clipStart + Int64(Double(s - c.startMs) / Double(c.speed))
                let dur = max(600, Int64(Double(e - s) / Double(c.speed)))
                p = p.addText(TextItem(text: line.text, startMs: start, durationMs: dur, y: 0.8, size: 0.05,
                                       style: style, animation: .pop))
                added += 1
                if added >= 120 { return p }
            }
        }
        return p
    }
}
