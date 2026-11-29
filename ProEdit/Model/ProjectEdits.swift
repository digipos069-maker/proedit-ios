import Foundation

// Every edit is a pure function: old project in, new project out.
// That makes undo/redo simple (keep the old values) and the logic easy to test.

/// Result of an edit that also says what should be selected afterwards.
struct EditResult {
    let project: Project
    let selectClipId: String?
}

let minSpeed: Float = 0.25
let maxSpeed: Float = 4

func clampSpeed(_ speed: Float) -> Float { speed.clamped(minSpeed, maxSpeed) }

func clampTrim(sourceDurationMs: Int64, startMs: Int64, endMs: Int64) -> (start: Int64, end: Int64) {
    let minLen = min(minClipMs, sourceDurationMs)
    let s = startMs.clamped(0, sourceDurationMs - minLen)
    let e = endMs.clamped(s + minLen, sourceDurationMs)
    return (s, e)
}

extension Project {
    // MARK: Clips

    /// Split the clip under the timeline position. nil if too close to an edge.
    func split(at globalMs: Int64) -> EditResult? {
        guard let pos = locate(globalMs) else { return nil }
        let clip = clips[pos.index]
        return splitClip(clip.id, sourceMs: clip.sourceTime(at: pos.offsetMs))
    }

    /// Split a clip at a time inside its source file. nil if either half would be too short.
    func splitClip(_ clipId: String, sourceMs: Int64) -> EditResult? {
        guard let index = indexOf(clipId) else { return nil }
        let clip = clips[index]
        if sourceMs - clip.startMs < minClipMs || clip.endMs - sourceMs < minClipMs { return nil }
        var first = clip
        first.endMs = sourceMs
        var second = clip
        second.id = newId()
        second.startMs = sourceMs
        second.transitionIn = .none
        var p = self
        p.clips[index] = first
        p.clips.insert(second, at: index + 1)
        return EditResult(project: p, selectClipId: second.id)
    }

    func deleteClip(_ clipId: String) -> EditResult? {
        guard let index = indexOf(clipId) else { return nil }
        var p = self
        p.clips.remove(at: index)
        return EditResult(project: p, selectClipId: nil)
    }

    /// Put a copy of the clip right after it.
    func duplicateClip(_ clipId: String) -> EditResult? {
        guard let index = indexOf(clipId) else { return nil }
        var copy = clips[index]
        copy.id = newId()
        copy.transitionIn = .none
        var p = self
        p.clips.insert(copy, at: index + 1)
        return EditResult(project: p, selectClipId: copy.id)
    }

    /// Set which part of the source the clip uses. Values are clamped to stay valid.
    func trimClip(_ clipId: String, startMs: Int64, endMs: Int64) -> EditResult? {
        guard let index = indexOf(clipId) else { return nil }
        let clip = clips[index]
        let (s, e) = clampTrim(sourceDurationMs: clip.sourceDurationMs, startMs: startMs, endMs: endMs)
        if s == clip.startMs && e == clip.endMs { return nil }
        var p = self
        p.clips[index].startMs = s
        p.clips[index].endMs = e
        return EditResult(project: p, selectClipId: clipId)
    }

    func appendClips(_ newClips: [Clip]) -> EditResult {
        var p = self
        p.clips += newClips
        return EditResult(project: p, selectClipId: newClips.first?.id)
    }

    func moveClip(_ clipId: String, to toIndex: Int) -> EditResult? {
        guard let index = indexOf(clipId), !clips.isEmpty else { return nil }
        let target = toIndex.clamped(0, clips.count - 1)
        if target == index { return nil }
        var p = self
        let clip = p.clips.remove(at: index)
        p.clips.insert(clip, at: target)
        return EditResult(project: p, selectClipId: clipId)
    }

    /// Change one clip (speed, volume, color, rotation...).
    func updateClip(_ clipId: String, _ change: (inout Clip) -> Void) -> Project {
        guard let index = indexOf(clipId) else { return self }
        var p = self
        change(&p.clips[index])
        return p
    }

    /// Change every clip the same way ("Use on all clips").
    func updateAllClips(_ change: (inout Clip) -> Void) -> Project {
        var p = self
        for i in p.clips.indices { change(&p.clips[i]) }
        return p
    }

    // MARK: Text and stickers

    func addText(_ item: TextItem) -> Project {
        let total = durationMs
        let start = item.startMs.clamped(0, max(0, total - 500))
        let dur = item.durationMs.clamped(500, max(500, total - start))
        var p = self
        var t = item
        t.startMs = start
        t.durationMs = dur
        p.texts.append(t)
        return p
    }

    func updateText(_ id: String, _ change: (inout TextItem) -> Void) -> Project {
        var p = self
        if let i = p.texts.firstIndex(where: { $0.id == id }) { change(&p.texts[i]) }
        return p
    }

    func deleteText(_ id: String) -> Project {
        var p = self
        p.texts.removeAll { $0.id == id }
        return p
    }

    func duplicateText(_ id: String) -> (Project, String)? {
        guard let t = texts.first(where: { $0.id == id }) else { return nil }
        var copy = t
        copy.id = newId()
        copy.y = min(t.y + 0.08, 0.95)
        var p = self
        p.texts.append(copy)
        return (p, copy.id)
    }

    func texts(at globalMs: Int64) -> [TextItem] { texts.filter { globalMs >= $0.startMs && globalMs < $0.endMs } }

    // MARK: Audio

    /// Add a sound at `atMs`. It is cut so it does not run past the end of the video.
    func addAudio(_ track: AudioTrack, at atMs: Int64) -> Project {
        let offset = atMs.clamped(0, max(0, durationMs - 500))
        let maxLen = max(500, durationMs - offset)
        var t = track
        t.offsetMs = offset
        t.endMs = min(track.startMs + maxLen, track.sourceDurationMs)
        var p = self
        p.audio.append(t)
        return p
    }

    func updateAudio(_ id: String, _ change: (inout AudioTrack) -> Void) -> Project {
        var p = self
        if let i = p.audio.firstIndex(where: { $0.id == id }) { change(&p.audio[i]) }
        return p
    }

    func deleteAudio(_ id: String) -> Project {
        var p = self
        p.audio.removeAll { $0.id == id }
        return p
    }

    /// Keep sounds and text inside the video after clips get shorter.
    func fitOverlaysToVideo() -> Project {
        let total = durationMs
        if total <= 0 { return self }
        let fittedAudio: [AudioTrack] = audio.compactMap { a in
            if a.offsetMs >= total { return nil }
            let maxLen = total - a.offsetMs
            var b = a
            if a.durationMs > maxLen { b.endMs = a.startMs + maxLen }
            return b
        }
        let fittedTexts: [TextItem] = texts.compactMap { t in
            if t.startMs >= total { return nil }
            var u = t
            if t.endMs > total { u.durationMs = max(300, total - t.startMs) }
            return u
        }
        if fittedAudio == audio && fittedTexts == texts { return self }
        var p = self
        p.audio = fittedAudio
        p.texts = fittedTexts
        return p
    }
}
