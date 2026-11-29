import AVFoundation
import Combine
import UIKit

/// Plays the edit in the editor. One AVPlayer with the built composition: hardware decoding,
/// the GPU compositor for looks, and the audio mix for clip sound, music and voice.
///
/// Changes that only affect the picture (color, rotation, flip, transitions) go straight to the
/// compositor and show on the next frame. Changes to timing (trim, speed, clips, sound) rebuild the
/// composition, which takes a few milliseconds because the media is already open.
@MainActor
final class PreviewEngine {
    let player = AVPlayer()
    weak var playerView: PlayerUIView?
    private var context: RenderContext?
    private var videoComposition: AVVideoComposition?
    private var audioMixPlan: AudioMixPlan?
    private var builtKey: Project?
    private var buildingKey: Project?
    private var buildTask: Task<Void, Never>?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var isSeeking = false
    private var pendingSeek: (time: CMTime, fast: Bool)?
    private var lastRedraw = Date.distantPast
    private var redrawScheduled = false

    /// Preview frames are made at this size (short side). Enough for a phone screen, light on the GPU.
    private let previewShortSide = 720

    var onTime: ((Int64) -> Void)?
    var onEnded: (() -> Void)?
    var onPlayingChanged: ((Bool) -> Void)?
    var onError: ((String) -> Void)?

    init() {
        player.automaticallyWaitsToMinimizeStalling = false
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.player.timeControlStatus == .playing else { return }
                self.onTime?(Int64((t.seconds * 1000).rounded()))
            }
        }
        statusObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let playing = p.timeControlStatus != .paused
            Task { @MainActor in self?.onPlayingChanged?(playing) }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, (note.object as? AVPlayerItem) === self.player.currentItem else { return }
                self.onEnded?()
            }
        }
    }

    func release() {
        buildTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        statusObserver?.invalidate()
    }

    var isPlaying: Bool { player.timeControlStatus != .paused }

    var currentMs: Int64 { Int64((player.currentTime().seconds * 1000).rounded()) }

    func play() { player.play() }

    func pause() { player.pause() }

    func setMuted(_ muted: Bool) { player.isMuted = muted }

    // MARK: Showing a project

    /// Show the whole project at `atMs`. Rebuilds only when timing changed.
    func show(_ project: Project, atMs: Int64) {
        let key = Self.structure(of: project)
        if key == builtKey, let context {
            // Titles and stickers are drawn by the screen on top of the video, not in the video.
            // When only they changed, the video frame stays the same: skip the redraw.
            var before = context.project
            var after = project
            before.texts = []
            after.texts = []
            context.project = project
            if before != after {
                if before.clips.map(\.volume) != after.clips.map(\.volume)
                    || before.audio.map(\.volume) != after.audio.map(\.volume),
                   let plan = audioMixPlan {
                    player.currentItem?.audioMix = CompositionBuilder.makeAudioMix(for: project, plan: plan)
                }
                if Self.withoutVolumes(before) != Self.withoutVolumes(after) { redraw() }
            }
            return
        }
        if key == buildingKey { return }
        rebuild(project, key: key, atMs: atMs)
    }

    /// Trim mode: show the whole source of one clip (at speed 1) so every frame can be reached.
    func showSource(_ clip: Clip, canvas: CanvasRatio, atSourceMs: Int64) {
        var full = clip
        full.startMs = 0
        full.endMs = clip.sourceDurationMs
        full.speed = 1
        full.transitionIn = .none
        let p = Project(id: "trim", name: "trim", clips: [full], canvas: canvas)
        rebuild(p, key: Self.structure(of: p), atMs: atSourceMs)
    }

    private func rebuild(_ project: Project, key: Project, atMs: Int64) {
        buildTask?.cancel()
        buildingKey = key
        let wasPlaying = isPlaying
        buildTask = Task {
            // Wait a moment: while a slider moves, only the last value gets built.
            try? await Task.sleep(nanoseconds: 30_000_000)
            if Task.isCancelled { return }
            do {
                let built = try await CompositionBuilder.build(project: project, shortSide: previewShortSide, fps: 30, drawTexts: false, photoMaxSide: 1600)
                if Task.isCancelled { return }
                let item = AVPlayerItem(asset: built.composition)
                item.videoComposition = built.videoComposition
                item.audioMix = built.audioMix
                item.audioTimePitchAlgorithm = .spectral // voices keep their pitch at other speeds
                self.playerView?.freezeFrame()
                self.context = built.context
                self.videoComposition = built.videoComposition
                self.audioMixPlan = built.audioMixPlan
                self.builtKey = key
                self.buildingKey = nil
                self.player.replaceCurrentItem(with: item)
                self.isSeeking = false
                self.pendingSeek = nil
                let targetMs = min(max(0, atMs), project.durationMs)
                await self.player.seek(to: cmTime(targetMs), toleranceBefore: .zero, toleranceAfter: .zero)
                if Task.isCancelled { return }
                if wasPlaying { self.player.play() }
                DispatchQueue.main.async { [weak self] in
                    self?.playerView?.unfreezeFrame()
                }
            } catch {
                self.buildingKey = nil
                self.playerView?.unfreezeFrame()
                if !Task.isCancelled { self.onError?(error.localizedDescription) }
            }
        }
    }

    /// Picture-only change while paused: ask for the frame again (at most ~30 times a second).
    func redraw() {
        if isPlaying { return }
        let since = Date().timeIntervalSince(lastRedraw)
        if since < 1.0 / 30 {
            if !redrawScheduled {
                redrawScheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + (1.0 / 30 - since)) { [weak self] in
                    self?.redrawScheduled = false
                    self?.redraw()
                }
            }
            return
        }
        lastRedraw = Date()
        guard let item = player.currentItem, let vc = videoComposition?.mutableCopy() as? AVVideoComposition else { return }
        // Setting a (copied) video composition makes the paused player draw the frame again.
        item.videoComposition = vc
        videoComposition = vc
    }

    // MARK: Seeking

    /// Fast seeks land on a nearby frame (smooth while dragging); exact seeks land on the frame.
    /// Only one seek runs at a time; the newest waiting one runs next.
    func seek(ms: Int64, fast: Bool) {
        let t = cmTime(max(0, ms))
        if isSeeking {
            pendingSeek = (t, fast)
            return
        }
        startSeek(t, fast: fast)
    }

    private func startSeek(_ t: CMTime, fast: Bool) {
        isSeeking = true
        let tol = fast ? CMTime(value: 80, timescale: 1000) : .zero
        player.seek(to: t, toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isSeeking = false
                if let next = self.pendingSeek {
                    self.pendingSeek = nil
                    self.startSeek(next.time, fast: next.fast)
                }
            }
        }
    }

    /// The parts of a project that need a rebuild when they change (picture-only and volume-only fields are reset).
    static func structure(of p: Project) -> Project {
        var s = withoutVolumes(p)
        s.name = ""
        s.texts = []
        s.updatedAt = 0
        s.createdAt = 0
        for i in s.clips.indices {
            s.clips[i].color = ColorSettings()
            s.clips[i].flipH = false
            s.clips[i].transitionIn = .none
            s.clips[i].videoEffect = .none
            s.clips[i].bodyEffect = .none
            s.clips[i].effectStrength = 0
            // Rotation matters only when it changes the shape of an "Original" canvas.
            if !(i == 0 && p.canvas == .original) { s.clips[i].rotation = 0 }
        }
        return s
    }

    private static func withoutVolumes(_ p: Project) -> Project {
        var copy = p
        for i in copy.clips.indices { copy.clips[i].volume = 1 }
        for i in copy.audio.indices { copy.audio[i].volume = 1 }
        return copy
    }
}
