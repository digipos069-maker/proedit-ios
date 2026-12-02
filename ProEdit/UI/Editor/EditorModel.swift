import AVFoundation
import Foundation

/// The part of a clip being trimmed. Kept as a draft until Done.
struct TrimDraft: Equatable {
    let clipId: String
    let uri: String
    let sourceDurationMs: Int64
    var startMs: Int64
    var endMs: Int64
    var previewMs: Int64
}

/// What is selected on the timeline.
enum Selection: Equatable {
    case clip(String)
    case text(String)
    case audio(String)
}

/// The tool panel open under the preview. Each one: live preview, choices, one slider, Done.
enum Panel: Equatable {
    case none, trim, speed, volume, filters, adjust, effects, transition, canvas, text, stickers, audio, record, autoEdit

    static let clipPanels: Set<Panel> = [.trim, .speed, .volume, .filters, .adjust, .effects, .transition]
    static let selectionPanels: Set<Panel> = clipPanels.union([.text, .audio])
}

/// Same behaviour as the Android EditorViewModel: every change is a pure edit, pushed on the undo
/// list, shown in the preview and saved in the background. Slider moves are "live" (shown at once,
/// one undo step when the finger lifts).
@MainActor
final class EditorModel: ObservableObject {
    @Published private(set) var loading = true
    @Published private(set) var missing = false
    @Published private(set) var project: Project?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var selection: Selection?
    @Published private(set) var panel: Panel = .none
    @Published private(set) var playheadMs: Int64 = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var trim: TrimDraft?
    @Published private(set) var recording = false
    @Published private(set) var recordStartMs: Int64 = 0
    @Published private(set) var busy = false
    @Published var message: String?

    let projectId: String
    let preview = PreviewEngine()
    let thumbnails = ThumbnailCache()
    /// Bumped when new thumbnails arrive, so the timeline redraws.
    @Published private(set) var thumbVersion = 0

    private let store = ProjectStore.shared
    private let recorder = VoiceRecorder()
    private var history: EditHistory?
    private var started = false

    init(projectId: String) {
        self.projectId = projectId
        thumbnails.onChange = { [weak self] in self?.thumbVersion &+= 1 }
        preview.onTime = { [weak self] ms in self?.followPlayback(ms) }
        preview.onPlayingChanged = { [weak self] playing in self?.isPlaying = playing }
        preview.onEnded = { [weak self] in
            guard let self else { return }
            self.isPlaying = false
            if self.recording { self.stopRecording() }
        }
        preview.onError = { [weak self] text in self?.say(text) }
    }

    func start() {
        if started { return }
        started = true
        guard let p = store.load(projectId) else {
            loading = false
            missing = true
            return
        }
        history = EditHistory(p)
        publish(p)
        preview.show(p, atMs: 0)
    }

    // MARK: Selected things

    var selectedClipId: String? { if case .clip(let id) = selection { return id }; return nil }
    var selectedClip: Clip? { selectedClipId.flatMap { id in project?.clips.first { $0.id == id } } }
    var selectedText: TextItem? {
        if case .text(let id) = selection { return project?.texts.first { $0.id == id } }
        return nil
    }
    var selectedAudio: AudioTrack? {
        if case .audio(let id) = selection { return project?.audio.first { $0.id == id } }
        return nil
    }

    /// Clip under the white line (or the trimmed one).
    var currentClip: Clip? {
        guard let p = project else { return nil }
        if let trim { return p.clips.first { $0.id == trim.clipId } }
        return p.locate(playheadMs).map { p.clips[$0.index] }
    }

    // MARK: Playback and scrubbing

    private func followPlayback(_ ms: Int64) {
        if trim != nil {
            trim?.previewMs = ms
        } else {
            playheadMs = min(ms, project?.durationMs ?? ms)
        }
    }

    func togglePlay() {
        guard let p = project else { return }
        if isPlaying {
            preview.pause()
            return
        }
        if trim == nil && playheadMs >= p.durationMs - 50 { scrub(to: 0, dragging: false) }
        preview.play()
    }

    func pause() { preview.pause() }

    func scrub(to ms: Int64, dragging: Bool) {
        guard let p = project else { return }
        let clamped = ms.clamped(0, p.durationMs)
        if isPlaying { preview.pause() }
        playheadMs = clamped
        preview.seek(ms: clamped, fast: dragging)
    }

    func scrubEnd() { preview.seek(ms: playheadMs, fast: false) }

    // MARK: Timeline handle trimming

    private enum HandleBaseline {
        case clip(id: String, edge: TimelineHandleEdge, startMs: Int64, endMs: Int64, sourceDurationMs: Int64, speed: Float, isImage: Bool)
        case text(id: String, edge: TimelineHandleEdge, startMs: Int64, durationMs: Int64, projectDurationMs: Int64)
        case audio(id: String, edge: TimelineHandleEdge, offsetMs: Int64, startMs: Int64, endMs: Int64, sourceDurationMs: Int64, projectDurationMs: Int64)
    }

    private var handleBaseline: HandleBaseline?

    func beginTimelineHandle(_ target: Selection, edge: TimelineHandleEdge) {
        if isPlaying { preview.pause() }
        guard let p = project else { return }
        switch target {
        case .clip(let id):
            guard let c = p.clips.first(where: { $0.id == id }) else { return }
            handleBaseline = .clip(id: id, edge: edge, startMs: c.startMs, endMs: c.endMs,
                                   sourceDurationMs: c.sourceDurationMs, speed: c.speed, isImage: c.isImage)
        case .text(let id):
            guard let t = p.texts.first(where: { $0.id == id }) else { return }
            handleBaseline = .text(id: id, edge: edge, startMs: t.startMs, durationMs: t.durationMs, projectDurationMs: p.durationMs)
        case .audio(let id):
            guard let a = p.audio.first(where: { $0.id == id }) else { return }
            handleBaseline = .audio(id: id, edge: edge, offsetMs: a.offsetMs, startMs: a.startMs, endMs: a.endMs,
                                    sourceDurationMs: a.sourceDurationMs, projectDurationMs: p.durationMs)
        }
    }

    func dragTimelineHandle(deltaMs: Int64) {
        guard let base = handleBaseline else { return }
        switch base {
        case .clip(let id, let edge, let start0, let end0, let srcDur, let speed, let isImage):
            live { p in
                p.updateClip(id) { c in
                    if isImage {
                        let d = edge == .left ? -deltaMs : deltaMs
                        c.endMs = (end0 + d).clamped(500, srcDur)
                    } else {
                        let dSrc = Int64((Double(deltaMs) * Double(speed)).rounded())
                        let minLen = min(minClipMs, srcDur)
                        if edge == .left {
                            c.startMs = (start0 + dSrc).clamped(0, end0 - minLen)
                        } else {
                            c.endMs = (end0 + dSrc).clamped(start0 + minLen, srcDur)
                        }
                    }
                }
            }
        case .text(let id, let edge, let start0, let dur0, let projDur):
            live { p in
                p.updateText(id) { t in
                    let end0 = start0 + dur0
                    if edge == .left {
                        let s = (start0 + deltaMs).clamped(0, max(0, end0 - 500))
                        t.startMs = s
                        t.durationMs = end0 - s
                    } else {
                        let maxDur = max(500, projDur - start0)
                        t.durationMs = (dur0 + deltaMs).clamped(500, maxDur)
                    }
                }
            }
        case .audio(let id, let edge, let offset0, let start0, let end0, let srcDur, let projDur):
            live { p in
                p.updateAudio(id) { a in
                    let dur0 = end0 - start0
                    if edge == .left {
                        let d = deltaMs.clamped(max(-offset0, -start0), max(0, dur0 - 500))
                        a.offsetMs = offset0 + d
                        a.startMs = start0 + d
                    } else {
                        let maxEnd = min(srcDur, start0 + max(500, projDur - offset0))
                        a.endMs = (end0 + deltaMs).clamped(start0 + 500, maxEnd)
                    }
                }
            }
        }
    }

    func endTimelineHandle() {
        handleBaseline = nil
        commitLive()
    }

    /// One tap. A title or sticker only gets selected (yellow border, drag and pinch work);
    /// its tool opens on a double tap (see openText). Sounds open their tool at once.
    func select(_ s: Selection?) {
        commitLive()
        // Tapping a selected title again keeps it selected (it may be the first tap of a double tap).
        if case .text = s, s == selection { return }
        let next = s == selection ? nil : s
        selection = next
        switch next {
        case .audio: panel = .audio
        default: panel = .none
        }
    }

    /// Double tap on a title or sticker (on the video or the timeline): open the Text tool.
    func openText(_ id: String) {
        commitLive()
        guard project?.texts.contains(where: { $0.id == id }) == true else { return }
        selection = .text(id)
        panel = .text
    }

    func openPanel(_ newPanel: Panel) {
        commitLive()
        // Clip tools work on the selected clip, or the one under the white line.
        if Panel.clipPanels.contains(newPanel) && selectedClipId == nil {
            guard let id = clipUnderPlayhead() else { return }
            selection = .clip(id)
        }
        if newPanel == .trim {
            // A photo has no frames to cut: its tool is a simple length slider.
            if selectedClip?.isImage == true {
                panel = .speed
                return
            }
            startTrim()
            return
        }
        panel = newPanel
    }

    func closePanel() {
        if trim != nil {
            finishTrim()
            return
        }
        if recording { stopRecording() }
        commitLive()
        if case .clip = selection {} else { selection = nil }
        panel = .none
    }

    /// Back button: close a panel, then clear the selection. Returns true when the editor can close.
    func back() -> Bool {
        if panel != .none { closePanel(); return false }
        if selection != nil { select(nil); return false }
        return true
    }

    // MARK: Clip edits

    private func clipUnderPlayhead() -> String? {
        guard let p = project, let pos = p.locate(playheadMs) else { return nil }
        return p.clips[pos.index].id
    }

    private func targetClipId() -> String? {
        if let id = selectedClipId, project?.indexOf(id) != nil { return id }
        return clipUnderPlayhead()
    }

    func splitAtPlayhead() {
        guard let r = project?.split(at: playheadMs) else {
            say("Move the white line inside a clip, a little away from its edges, then tap Split.")
            return
        }
        commit(r)
    }

    func duplicateSelected() {
        guard let id = targetClipId(), let r = project?.duplicateClip(id) else { return }
        commit(r)
    }

    func deleteSelected() {
        guard let id = targetClipId(), let p = project else { return }
        if p.clips.count == 1 {
            say("A video needs at least one clip. Add another clip first.")
            return
        }
        if let r = p.deleteClip(id) { commit(r) }
    }

    func moveSelected(_ by: Int) {
        guard let id = targetClipId(), let p = project, let i = p.indexOf(id) else { return }
        guard let r = p.moveClip(id, to: i + by) else {
            say(by < 0 ? "This clip is already first." : "This clip is already last.")
            return
        }
        commit(r, playheadAtClipStart: id)
    }

    func rotateSelected() {
        guard let id = targetClipId(), let p = project else { return }
        commitProject(p.updateClip(id) { $0.rotation = ($0.rotation + 90) % 360 })
        selection = .clip(id)
    }

    func flipSelected() {
        guard let id = targetClipId(), let p = project else { return }
        commitProject(p.updateClip(id) { $0.flipH.toggle() })
        selection = .clip(id)
    }

    /// Slider moves: update live, without filling the undo list. Saved when the finger lifts.
    func setSpeedLive(_ speed: Float) { liveClip { $0.speed = clampSpeed(speed) } }

    func setImageLengthLive(_ ms: Int64) {
        liveClip { $0.endMs = $0.startMs + ms.clamped(500, $0.sourceDurationMs - $0.startMs) }
    }

    func setVolumeLive(_ v: Float) { liveClip { $0.volume = v.clamped(0, 2) } }

    func toggleMute() {
        guard let clip = selectedClip else { return }
        liveClip { $0.volume = clip.volume > 0 ? 0 : 1 }
        commitLive()
    }

    func setColorLive(_ c: ColorSettings) { liveClip { $0.color = c } }

    func colorOnAllClips() {
        guard let clip = selectedClip, let p = project else { return }
        commitProject(p.updateAllClips { $0.color = clip.color })
        say("Look used on all clips.")
    }

    // MARK: Effects

    func setVideoEffectLive(_ e: VideoEffectId) { liveClip { $0.videoEffect = e } }
    func setBodyEffectLive(_ e: BodyEffectId) { liveClip { $0.bodyEffect = e } }
    func setEffectStrengthLive(_ v: Float) { liveClip { $0.effectStrength = v.clamped(0, 1) } }

    func effectsOnAllClips() {
        guard let clip = selectedClip, let p = project else { return }
        commitProject(p.updateAllClips {
            $0.videoEffect = clip.videoEffect
            $0.bodyEffect = clip.bodyEffect
            $0.effectStrength = clip.effectStrength
        })
        say("Effects used on all clips.")
    }

    /// The cut a transition belongs to: after the selected clip (or before it, for the last clip).
    func transitionTargetIndex() -> Int? {
        guard let p = project, p.clips.count >= 2, let i = p.indexOf(selectedClipId) else { return nil }
        return i < p.clips.count - 1 ? i + 1 : i
    }

    func setTransition(_ t: Transition) {
        guard let p = project else { return }
        guard let i = transitionTargetIndex() else {
            say("Add another clip first. A transition goes between two clips.")
            return
        }
        commitProject(p.updateClip(p.clips[i].id) { $0.transitionIn = t })
        // Show the transition: put the white line a little before the cut.
        scrub(to: max(0, p.clipStartMs(i) - 700), dragging: false)
    }

    func transitionOnAll(_ t: Transition) {
        guard var p = project else { return }
        for i in p.clips.indices where i > 0 { p.clips[i].transitionIn = t }
        commitProject(p)
        say("Transition used between all clips.")
    }

    func setCanvas(_ r: CanvasRatio) {
        guard var p = project else { return }
        p.canvas = r
        commitProject(p)
    }

    func addClips(_ items: [PickedMedia]) {
        busy = true
        Task {
            var clips: [Clip] = []
            for item in items {
                if let c = await MediaLibrary.shared.readClip(uri: item.uri, isImage: item.isImage) { clips.append(c) }
            }
            busy = false
            if clips.count < items.count { say("Some clips could not be opened and were skipped.") }
            if !clips.isEmpty, let p = project { commit(p.appendClips(clips)) }
        }
    }

    // MARK: Text and stickers

    func addText() {
        guard let p = project else { return }
        let item = TextItem(text: "Your text", startMs: playheadMs)
        commitProject(p.addText(item))
        selection = .text(item.id)
        panel = .text
    }

    func addSticker(_ emoji: String) {
        guard let p = project else { return }
        let item = TextItem(text: emoji, startMs: playheadMs, y: 0.45, size: 0.14, isSticker: true)
        commitProject(p.addText(item))
        selection = .text(item.id)
        panel = .text
    }

    func updateTextLive(_ change: (inout TextItem) -> Void) {
        guard let id = selectedText?.id else { return }
        live { $0.updateText(id, change) }
    }

    /// Drag or pinch on the preview.
    func moveText(_ id: String, x: Float, y: Float, size: Float) {
        if selectedText?.id != id { commitLive(); selection = .text(id) }
        updateTextLive { $0.x = x; $0.y = y; $0.size = size }
    }

    func textStartHere() {
        guard let t = selectedText, let p = project else { return }
        let start = playheadMs.clamped(0, max(0, p.durationMs - 500))
        let dur = max(500, min(t.durationMs, p.durationMs - start))
        commitProject(p.updateText(t.id) { $0.startMs = start; $0.durationMs = dur })
    }

    func duplicateText() {
        guard let id = selectedText?.id, let r = project?.duplicateText(id) else { return }
        commitProject(r.0)
        selection = .text(r.1)
    }

    func deleteText() {
        guard let id = selectedText?.id, let p = project else { return }
        commitProject(p.deleteText(id))
        selection = nil
        panel = .none
    }

    // MARK: Music and voiceover

    func addMusic(_ url: URL) {
        busy = true
        Task {
            defer { busy = false }
            guard let uri = try? MediaLibrary.importFile(url),
                  let dur = await MediaLibrary.shared.audioDurationMs(uri: uri), let p = project else {
                say("That song could not be opened. Try another file.")
                return
            }
            let name = url.deletingPathExtension().lastPathComponent
            let at = p.durationMs - playheadMs < 1_000 ? 0 : playheadMs
            let track = AudioTrack(uri: uri, name: name, sourceDurationMs: dur, fadeOutMs: 1_500)
            commitProject(p.addAudio(track, at: at))
            selection = .audio(track.id)
            panel = .audio
        }
    }

    func updateAudioLive(_ change: (inout AudioTrack) -> Void) {
        guard let id = selectedAudio?.id else { return }
        live { $0.updateAudio(id, change) }
    }

    /// Pick where in the song to start, keeping it inside the video.
    func setAudioSourceStartLive(_ startMs: Int64) {
        guard let p = project else { return }
        updateAudioLive { a in
            let s = startMs.clamped(0, max(0, a.sourceDurationMs - 500))
            let maxLen = max(500, p.durationMs - a.offsetMs)
            a.startMs = s
            a.endMs = min(s + maxLen, a.sourceDurationMs)
        }
    }

    func audioStartHere() {
        guard let a = selectedAudio, let p = project else { return }
        let at = playheadMs.clamped(0, max(0, p.durationMs - 500))
        let maxLen = p.durationMs - at
        commitProject(p.updateAudio(a.id) { $0.offsetMs = at; $0.endMs = min($0.startMs + maxLen, $0.sourceDurationMs) })
    }

    func deleteAudio() {
        guard let id = selectedAudio?.id, let p = project else { return }
        commitProject(p.deleteAudio(id))
        selection = nil
        panel = .none
    }

    /// Ask for the microphone, then record from the white line while the video plays silently.
    func record() {
        Task {
            if await VoiceRecorder.askPermission() {
                startRecording()
            } else {
                say("ProEdit needs the microphone to record your voice. Turn it on in Settings > ProEdit.")
            }
        }
    }

    private func startRecording() {
        guard let p = project, !recording else { return }
        if playheadMs >= p.durationMs - 500 { scrub(to: 0, dragging: false) }
        guard recorder.start() else {
            say("The microphone could not start. Is another app using it?")
            return
        }
        preview.setMuted(true)
        recording = true
        recordStartMs = playheadMs
        preview.play()
    }

    func stopRecording() {
        guard recording else { return }
        preview.pause()
        preview.setMuted(false)
        let uri = recorder.stop()
        recording = false
        guard let p = project else { return }
        guard let uri else {
            say("That was too short to keep. Hold on a little longer.")
            return
        }
        let start = recordStartMs
        Task {
            guard let dur = await MediaLibrary.shared.audioDurationMs(uri: uri) else { return }
            let count = p.audio.filter { $0.kind == .voice }.count + 1
            let track = AudioTrack(uri: uri, name: "Voiceover \(count)", kind: .voice, sourceDurationMs: dur)
            commitProject((project ?? p).addAudio(track, at: start))
            selection = .audio(track.id)
            panel = .audio
        }
    }

    // MARK: Undo

    func undo() {
        if trim != nil {
            cancelTrim()
            return
        }
        commitLive()
        if let p = history?.undo() { applyFromHistory(p) }
    }

    func redo() {
        if trim != nil { return }
        commitLive()
        if let p = history?.redo() { applyFromHistory(p) }
    }

    /// Undo is possible: earlier steps, a trim in progress, or a slider change waiting.
    var undoEnabled: Bool { canUndo || trim != nil || project != history?.current }

    // MARK: Trim panel

    private func startTrim() {
        guard let id = targetClipId(), let p = project, let i = p.indexOf(id) else { return }
        let clip = p.clips[i]
        preview.pause()
        preview.showSource(clip, canvas: p.canvas, atSourceMs: clip.startMs)
        selection = .clip(id)
        panel = .trim
        trim = TrimDraft(clipId: id, uri: clip.uri, sourceDurationMs: clip.sourceDurationMs,
                         startMs: clip.startMs, endMs: clip.endMs, previewMs: clip.startMs)
    }

    /// A handle moved. `seekMs` is the source time to show in the preview.
    func updateTrim(startMs: Int64, endMs: Int64, seekMs: Int64) {
        guard var d = trim else { return }
        let (s, e) = clampTrim(sourceDurationMs: d.sourceDurationMs, startMs: startMs, endMs: endMs)
        d.startMs = s
        d.endMs = e
        d.previewMs = seekMs.clamped(0, d.sourceDurationMs)
        trim = d
        preview.seek(ms: d.previewMs, fast: true)
    }

    func trimDragEnd() {
        guard let d = trim else { return }
        preview.seek(ms: d.previewMs, fast: false)
    }

    /// Look at a frame inside the source (tap or drag in the middle of the trim strip).
    func previewInTrim(_ sourceMs: Int64, dragging: Bool) {
        guard var d = trim else { return }
        d.previewMs = sourceMs.clamped(0, d.sourceDurationMs)
        preview.pause()
        trim = d
        preview.seek(ms: d.previewMs, fast: dragging)
    }

    func finishTrim() {
        guard let d = trim, let p = project else { return }
        let result = p.trimClip(d.clipId, startMs: d.startMs, endMs: d.endMs)
        trim = nil
        panel = .none
        if let result { commit(result, playheadAtClipStart: d.clipId) } else { showProjectAtClip(d.clipId) }
    }

    func cancelTrim() {
        guard let d = trim else { return }
        trim = nil
        panel = .none
        showProjectAtClip(d.clipId)
    }

    /// "Split here" in the trim panel: cut the clip at the frame shown in the preview.
    func splitInTrim() {
        guard let d = trim, let p = project else { return }
        let trimmed = p.trimClip(d.clipId, startMs: d.startMs, endMs: d.endMs)?.project ?? p
        guard let split = trimmed.splitClip(d.clipId, sourceMs: d.previewMs) else {
            say("Move the picture inside the kept part, a little away from the edges, then tap Split here.")
            return
        }
        trim = nil
        panel = .none
        commit(split, playheadAtClipStart: split.selectClipId)
    }

    func duplicateInTrim() {
        finishTrim()
        duplicateSelected()
    }

    func deleteInTrim() {
        guard let d = trim else { return }
        if (project?.clips.count ?? 0) <= 1 {
            say("A video needs at least one clip. Add another clip first.")
            return
        }
        trim = nil
        panel = .none
        if let r = project?.deleteClip(d.clipId) { commit(r) }
    }

    // MARK: Saving

    /// Save now (before leaving the editor or going to the background).
    func flush() {
        commitLive()
        if let p = history?.current { store.saveNow(p) }
    }

    func leave() {
        if recording { stopRecording() }
        preview.pause()
        flush()
    }

    func close() {
        leave()
        preview.release()
    }

    // MARK: Auto edit (Bring your own AI)

    @Published private(set) var autoEditing = false
    @Published private(set) var autoEditStatus: String?
    @Published private(set) var autoEditSummary: String?
    /// The project before the last auto edit, so Regenerate starts again from the user's own clips.
    private var autoEditBase: Project?
    /// What the last auto edit made. Regenerate is offered while the project still matches it.
    private var autoEditResult: Project?
    private var autoEditTask: Task<Void, Never>?

    var canRegenerate: Bool { autoEditResult != nil && autoEditResult == project }

    func runAutoEdit(_ request: String) {
        guard !autoEditing, let current = project, !current.clips.isEmpty else { return }
        guard let client = AISettings.currentClient() else {
            say(AIError.noKey.errorDescription ?? "Add your AI key first.")
            return
        }
        commitLive()
        preview.pause()
        let base = canRegenerate ? (autoEditBase ?? current) : current
        autoEditing = true
        autoEditSummary = nil
        autoEditStatus = "Getting ready..."
        autoEditTask = Task { [weak self] in
            do {
                let result = try await AutoEditor.run(base: base, request: request, client: client) { text in
                    self?.autoEditStatus = text
                }
                guard let self, !Task.isCancelled else { return }
                self.autoEditBase = base
                self.playheadMs = 0
                self.commit(EditResult(project: result.project, selectClipId: nil))
                self.autoEditResult = self.project
                self.autoEditSummary = result.summary
                self.say("Auto edit done. Tap Undo to go back.")
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.say(error.localizedDescription)
            }
            self?.autoEditing = false
            self?.autoEditStatus = nil
        }
    }

    func cancelAutoEdit() {
        autoEditTask?.cancel()
        autoEditTask = nil
        autoEditing = false
        autoEditStatus = nil
    }

    // MARK: Internals

    private func liveClip(_ change: (inout Clip) -> Void) {
        guard let id = selectedClipId else { return }
        live { $0.updateClip(id, change) }
    }

    /// Show a change now, without adding an undo step yet.
    private func live(_ change: (Project) -> Project) {
        guard let p = project else { return }
        let next = change(p)
        project = next
        if trim == nil { preview.show(next, atMs: playheadMs) }
    }

    /// Turn the live change into one undo step (slider released or panel closed).
    func commitLive() {
        guard let h = history, let shown = project, shown != h.current else { return }
        commitProject(shown)
    }

    private func commitProject(_ p: Project) { commit(EditResult(project: p, selectClipId: nil), keepSelection: true) }

    private func commit(_ result: EditResult, playheadAtClipStart: String? = nil, keepSelection: Bool = false) {
        guard history != nil else { return }
        var fitted = result.project.fitOverlaysToVideo()
        fitted.updatedAt = nowMs()
        history?.push(fitted)
        guard let p = history?.current else { return }
        if !keepSelection { selection = result.selectClipId.map { .clip($0) } }
        if let id = playheadAtClipStart, let i = p.indexOf(id) {
            playheadMs = p.clipStartMs(i)
        }
        playheadMs = playheadMs.clamped(0, p.durationMs)
        publish(p)
        if trim == nil { preview.show(p, atMs: playheadMs) }
        store.save(p)
    }

    private func applyFromHistory(_ p: Project) {
        publish(p)
        preview.show(p, atMs: playheadMs)
        var saved = p
        saved.updatedAt = nowMs()
        store.save(saved)
    }

    private func showProjectAtClip(_ clipId: String) {
        guard let p = project else { return }
        playheadMs = p.indexOf(clipId).map { p.clipStartMs($0) } ?? 0
        preview.show(p, atMs: playheadMs) // rebuilds: the trim view showed another composition
    }

    private func publish(_ p: Project) {
        guard let h = history else { return }
        var sel = selection
        switch sel {
        case .clip(let id): if p.indexOf(id) == nil { sel = nil }
        case .text(let id): if !p.texts.contains(where: { $0.id == id }) { sel = nil }
        case .audio(let id): if !p.audio.contains(where: { $0.id == id }) { sel = nil }
        case nil: break
        }
        loading = false
        project = p
        canUndo = h.canUndo
        canRedo = h.canRedo
        playheadMs = playheadMs.clamped(0, p.durationMs)
        selection = sel
        if sel == nil && Panel.selectionPanels.contains(panel) { panel = .none }
    }

    func say(_ text: String) {
        message = text
        let current = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            if self?.message == current { self?.message = nil }
        }
    }
}
