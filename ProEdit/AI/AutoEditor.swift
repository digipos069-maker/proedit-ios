import Foundation

/// Ready-made requests, so the user can auto edit with one tap.
enum AutoEditPreset: String, CaseIterable, Identifiable {
    case highlight, tiktok, vlog, cinematic, travel

    var id: String { rawValue }

    var label: String {
        switch self {
        case .highlight: return "Highlight"
        case .tiktok: return "TikTok"
        case .vlog: return "Vlog"
        case .cinematic: return "Cinematic"
        case .travel: return "Travel"
        }
    }

    var request: String {
        switch self {
        case .highlight:
            return "A 20 to 40 second highlight reel: only the best moments, a strong opening shot, cuts on the beat, a clean or warm grade, a slow-motion ramp on the single best moment."
        case .tiktok:
            return "A fast, energetic vertical TikTok of 15 to 30 seconds: 9:16, hook in the first second, cuts of 0.5 to 2 seconds on the beat, vivid grade, one speed ramp, a short punchy title, captions if people talk."
        case .vlog:
            return "A relaxed vlog that keeps the story in time order: keep moments where people talk or something happens, cut dead time, natural clean grade, captions for speech, a short title at the start."
        case .cinematic:
            return "A slow cinematic film: 16:9, longer shots of 3 to 6 seconds, cinematic grade, fade transitions, slow-motion ramps and gentle zoom in on wide shots, an elegant title."
        case .travel:
            return "A travel reel: the most beautiful places first, warm grade, cuts on the beat, flash transitions on big moments, a speed-up ramp on moving shots, a title with the place name if you can tell it."
        }
    }
}

/// One auto edit, from start to finish:
/// 1. the phone analyses the clips (free, on device),
/// 2. ProEdit AI (or the user's own AI) makes the creative plan,
/// 3. ProEdit's pro styles build the timeline.
enum AutoEditor {
    /// Pictures sent to the AI in total. Fewer = faster and cheaper.
    static let maxFrames = 24

    /// Same instructions as the ProEdit AI server (server/proedit-ai/src/prompt.ts); used with the user's own key.
    static let systemPrompt = """
    You are a senior video editor working inside ProEdit, a mobile video editor. You get numbered \
    clips with an analysis made on the phone (best moments, parts to avoid, scene changes, faces, \
    what people say, the music's beats) plus some frames, and what the user wants. You do not edit \
    pixels: you return an edit plan that ProEdit carries out with its own pro effects.

    Edit like a professional:
    - Open with the strongest, clearest shot (a hook in the first 1-2 seconds).
    - Use the "best moments"; never use the "avoid" parts (blurry, shaky or dark).
    - Vary shot length to match the energy; cut on action or on the beat. When music beats are \
    given, set "beatSync": true and make segment lengths close to whole beats.
    - Tell a story: build up, peak, and a calm or memorable ending shot.
    - Use speed ramps sparingly ("slowmo" on the single best action moment, "speedup" on long \
    moving shots). Use "zoomIn" now and then on static wide shots; use "shake" only on a big hit.
    - Keep one consistent color grade. Use transitions rarely; hard cuts look most professional.
    - If people talk and it matters, keep their sentences whole and set "captions": true.
    - Titles: at most 2, short, in the language the user wrote in.

    Reply with ONE JSON object only, no other text, in exactly this shape:
    {
      "summary": "one short sentence saying what you made",
      "canvas": "original" | "9:16" | "16:9" | "1:1" | "4:5",
      "grade": "clean" | "warm" | "cinematic" | "moody" | "vivid" | "vintage" | "bw" | "dreamy",
      "transition": "none" | "fade" | "flash",
      "beatSync": true,
      "captions": false,
      "captionStyle": "box" | "outline" | "highlight" | "shadow" | "glow",
      "segments": [
        {"clip": 1, "start": 0.0, "end": 3.5, "speed": 1.0, "ramp": "none" | "slowmo" | "speedup",
         "transition": "optional, transition INTO this segment", "effect": "none" | "zoomIn" | "shake"}
      ],
      "titles": [
        {"text": "short title", "start": 0.0, "duration": 2.5,
         "style": "shadow" | "box" | "outline" | "highlight" | "glow",
         "position": "top" | "center" | "bottom", "animation": "pop" | "fade" | "slideUp"}
      ]
    }

    Rules: "segments" is the new timeline in play order. "clip" is the clip number (from 1). \
    "start" and "end" are seconds inside that clip, within its usable range, at least 0.5 s apart. \
    For a photo only the length (end - start) is used. You may skip clips, reorder them, or use \
    different parts of one clip more than once. "speed" is 0.25 to 4 (1 = normal).
    """

    static func run(base: Project, request: String,
                    onProgress: @escaping @MainActor (String) -> Void) async throws -> (project: Project, summary: String) {
        let engine = AISettings.engine
        var ownClient: AIProvider?
        if engine == .ownKey {
            guard let c = AISettings.currentClient() else { throw AIError.noKey }
            ownClient = c
        } else if !ProEditCloud.isConfigured {
            throw AIError.info("ProEdit AI is not set up in this build yet. You can use your own AI key in Advanced.")
        }

        let analysis = await ClipAnalyzer.analyze(base, listen: AISettings.captionsFromSpeech, onProgress: onProgress)
        try Task.checkCancellation()
        let summary = describe(base, analysis)
        let frames = pickFrames(analysis)
        let ask = request.trimmingCharacters(in: .whitespacesAndNewlines)
        let wanted = ask.isEmpty ? AutoEditPreset.highlight.request : ask

        let plan: AutoEditPlan
        var note: String?
        if let client = ownClient {
            await onProgress("\(client.kind.shortLabel) is planning your edit...")
            let prompt = "\(summary)\n\nWhat I want: \(wanted)\n\nReply with the JSON edit plan only."
            plan = try AutoEditPlan.parse(try await client.generate(system: systemPrompt, prompt: prompt, images: frames))
        } else {
            await onProgress("ProEdit AI is planning your edit...")
            let r = try await ProEditCloud.autoEdit(request: wanted, summary: summary, frames: frames)
            plan = r.plan
            if let left = r.remaining { note = "\(left) free auto edit\(left == 1 ? "" : "s") left today." }
        }
        try Task.checkCancellation()
        await onProgress("Building your timeline...")
        let project = try plan.apply(to: base, analysis: analysis)
        var text = plan.summary ?? "Auto edit is ready. You can still change anything by hand."
        if let note { text += " " + note }
        return (project, text)
    }

    // MARK: What the AI is told

    static func describe(_ project: Project, _ analysis: ProjectAnalysis) -> String {
        var out = ["My clips (times are seconds inside each clip):"]
        for (i, clip) in project.clips.enumerated() {
            let a = analysis.clips[safe: i]
            let n = i + 1
            if clip.isImage {
                let faces = a?.samples.first?.faces ?? 0
                out.append("Clip \(n): photo\(faces > 0 ? ", \(faces) face(s)" : "").")
                continue
            }
            var line = "Clip \(n): video, usable \(s(clip.startMs))-\(s(clip.endMs))s"
            if let a {
                line += a.brightness < 0.25 ? ", dark" : ""
                if !a.best.isEmpty {
                    line += "; best moments: " + a.best.map { m in
                        "\(s(m.startMs))-\(s(m.endMs))s (score \(String(format: "%.2f", m.score))\(m.faces > 0 ? ", \(m.faces) face(s)" : ""))"
                    }.joined(separator: ", ")
                }
                if !a.bad.isEmpty { line += "; avoid: " + a.bad.prefix(5).map { "\(s($0.startMs))-\(s($0.endMs))s" }.joined(separator: ", ") }
                if !a.sceneCuts.isEmpty { line += "; scene changes at " + a.sceneCuts.prefix(8).map { "\(s($0))s" }.joined(separator: ", ") }
                let moving = a.samples.filter { $0.motion > 0.05 }.count
                if !a.samples.isEmpty && moving * 2 > a.samples.count { line += "; camera moving a lot" }
            }
            out.append(line + ".")
            if let speech = a?.speech, !speech.isEmpty {
                out.append("  Speech in clip \(n): " + speech.prefix(25).map { "[\(s($0.startMs))-\(s($0.endMs))s] \($0.text)" }.joined(separator: " "))
            }
        }
        if let m = analysis.music {
            let beatLen = 60 / m.bpm
            out.append("Music: about \(Int(m.bpm.rounded())) BPM (one beat = \(String(format: "%.2f", beatLen))s), \(m.beats.count) beats. Cuts will be moved onto the beat.")
        } else {
            out.append("No music added yet.")
        }
        out.append("Current canvas: \(project.canvas.label). Current length: \(s(project.durationMs))s.")
        return out.joined(separator: "\n")
    }

    /// The best-looking frames, spread over each clip, about \(maxFrames) in all.
    static func pickFrames(_ analysis: ProjectAnalysis) -> [AIImage] {
        let clips = analysis.clips
        guard !clips.isEmpty else { return [] }
        let perClip = max(1, min(6, maxFrames / clips.count))
        var frames: [AIImage] = []
        for a in clips {
            let usable = a.samples.filter { $0.jpeg != nil }
            guard !usable.isEmpty else { continue }
            if a.isImage, let j = usable[0].jpeg {
                frames.append(AIImage(label: "Clip \(a.index + 1) (photo):", jpeg: j))
                continue
            }
            // Split the clip into equal parts and take the best frame of each part.
            let bins = min(perClip, usable.count)
            for b in 0..<bins {
                let lo = usable.count * b / bins, hi = max(lo + 1, usable.count * (b + 1) / bins)
                guard let best = usable[lo..<hi].max(by: { $0.score < $1.score }), let j = best.jpeg else { continue }
                frames.append(AIImage(label: "Clip \(a.index + 1) at \(s(best.timeMs))s (score \(String(format: "%.2f", best.score))):", jpeg: j))
            }
        }
        return Array(frames.prefix(maxFrames))
    }

    private static func s(_ ms: Int64) -> String { String(format: "%.1f", Double(ms) / 1000) }
}
