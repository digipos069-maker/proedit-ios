import AVFoundation
import Foundation
import UIKit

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

    var icon: String {
        switch self {
        case .highlight: return "star.fill"
        case .tiktok: return "bolt.fill"
        case .vlog: return "person.wave.2.fill"
        case .cinematic: return "film"
        case .travel: return "airplane"
        }
    }

    var request: String {
        switch self {
        case .highlight:
            return "Make a 20 to 40 second highlight reel. Keep only the best, most interesting moments, cut boring or shaky parts, and keep the story in time order."
        case .tiktok:
            return "Make a fast, energetic vertical TikTok of about 15 to 30 seconds. Short cuts of 1 to 3 seconds, strong first shot, 9:16 canvas, vivid look, one short punchy title at the start."
        case .vlog:
            return "Make a relaxed vlog that keeps the story in order. Keep moments where people talk or something happens, cut dead time, natural look, a short title at the start."
        case .cinematic:
            return "Make a slow, cinematic edit with longer shots of 3 to 6 seconds, a dramatic or film look, fade transitions and slight zoom in on wide shots. 16:9 canvas."
        case .travel:
            return "Make a travel reel with the most beautiful places first, warm look, flash or fade transitions and a title with the place name if you can tell it."
        }
    }
}

/// Runs one auto edit: looks at the clips, asks the chosen AI for a plan, builds the new timeline.
enum AutoEditor {
    /// Pictures sent to the AI in total. Fewer pictures = faster and cheaper for the user.
    static let maxFrames = 36
    static let frameSide: CGFloat = 512

    static let systemPrompt = """
    You are the auto edit assistant inside ProEdit, a mobile video editor. You get numbered clips \
    (frames with their time in seconds, plus each clip's length) and the user's request. \
    You do not edit pixels; you return an edit plan that ProEdit carries out.

    Reply with ONE JSON object only, no other text, in exactly this shape:
    {
      "summary": "one short sentence saying what you made",
      "canvas": "original" | "9:16" | "16:9" | "1:1" | "4:5",
      "filter": "original" | "vivid" | "warm" | "cool" | "mono" | "vintage" | "fade" | "drama",
      "transition": "none" | "fade" | "flash",
      "segments": [
        {"clip": 1, "start": 0.0, "end": 3.5, "speed": 1.0,
         "filter": "optional, same values as above",
         "transition": "optional, transition INTO this segment",
         "effect": "none" | "zoomIn" | "shake"}
      ],
      "titles": [
        {"text": "short title", "start": 0.0, "duration": 2.5,
         "style": "shadow" | "box" | "outline" | "highlight" | "glow",
         "position": "top" | "center" | "bottom"}
      ]
    }

    Rules:
    - "segments" is the new timeline in play order. "clip" is the clip number given to you (starting at 1).
    - "start" and "end" are seconds inside that clip and must stay within the clip's usable range. \
    Each segment must be at least 0.5 seconds long. For a photo, only the length (end - start) is used.
    - You may skip clips, reorder them, or use different parts of the same clip more than once.
    - "speed" is between 0.25 and 4 (1 = normal). Use it rarely.
    - Titles are optional; use at most 3, keep them short, and write them in the language the user wrote in.
    - Base your choices on what you actually see in the frames.
    """

    /// Clips described for the AI, plus frames from each one.
    static func collect(_ project: Project, onProgress: @escaping @MainActor (String) -> Void) async -> (text: String, images: [AIImage]) {
        let clips = project.clips
        var lines: [String] = []
        var images: [AIImage] = []
        let perClip = max(1, min(8, maxFrames / max(1, clips.count)))

        for (i, clip) in clips.enumerated() {
            let n = i + 1
            await onProgress("Looking at clip \(n) of \(clips.count)...")
            if clip.isImage {
                lines.append("Clip \(n): photo (shown for \(secs(clip.durationMs))s now).")
                if images.count < maxFrames, let cg = await MediaLibrary.shared.image(for: clip.uri, maxSide: frameSide),
                   let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.6) {
                    images.append(AIImage(label: "Clip \(n) (photo):", jpeg: jpeg))
                }
                continue
            }
            lines.append("Clip \(n): video, usable range \(secs(clip.startMs))s to \(secs(clip.endMs))s (file is \(secs(clip.sourceDurationMs))s long).")
            guard let asset = await MediaLibrary.shared.asset(for: clip.uri) else { continue }
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: frameSide, height: frameSide)
            let tol = CMTime(value: 300, timescale: 1000)
            gen.requestedTimeToleranceBefore = tol
            gen.requestedTimeToleranceAfter = tol
            let span = max(1, clip.endMs - clip.startMs)
            // About one picture every 1 to 2 seconds, up to the per-clip limit.
            let count = Int(min(Int64(perClip), max(1, span / 1_500)))
            let step = span / Int64(count)
            for k in 0..<count {
                if images.count >= maxFrames { break }
                let t = clip.startMs + step * Int64(k) + step / 2
                guard let cg = try? await gen.image(at: cmTime(t)).image,
                      let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.6) else { continue }
                images.append(AIImage(label: "Clip \(n) at \(secs(t))s:", jpeg: jpeg))
            }
        }
        return (lines.joined(separator: "\n"), images)
    }

    /// The whole auto edit. `base` is the project as it was before any auto edit, so Regenerate
    /// always starts from the user's own clips.
    static func run(base: Project, request: String, client: AIProvider,
                    onProgress: @escaping @MainActor (String) -> Void) async throws -> (project: Project, summary: String) {
        let (clipText, images) = await collect(base, onProgress: onProgress)
        let ask = request.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = """
        My clips:
        \(clipText)

        Current canvas: \(base.canvas.label).

        What I want: \(ask.isEmpty ? AutoEditPreset.highlight.request : ask)

        Reply with the JSON edit plan only.
        """
        await onProgress("Asking \(client.kind.shortLabel) for an edit plan...")
        let answer = try await client.generate(system: systemPrompt, prompt: prompt, images: images)
        let plan = try AutoEditPlan.parse(answer)
        await onProgress("Building your timeline...")
        let project = try plan.apply(to: base)
        return (project, plan.summary ?? "Auto edit is ready. You can still change anything by hand.")
    }

    private static func secs(_ ms: Int64) -> String { String(format: "%.1f", Double(ms) / 1000) }
}
