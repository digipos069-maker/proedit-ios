import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct EditorView: View {
    let projectId: String
    @StateObject private var model: EditorModel
    @EnvironmentObject private var router: AppRouter
    @Environment(\.scenePhase) private var scenePhase
    @State private var addingClips = false
    @State private var pickingMusic = false

    init(projectId: String) {
        self.projectId = projectId
        _model = StateObject(wrappedValue: EditorModel(projectId: projectId))
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if model.missing {
                Text("This video project could not be opened.").foregroundStyle(Pro.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let project = model.project {
                editor(project)
            } else {
                ProgressView().tint(Pro.coral).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Pro.black.ignoresSafeArea())
        // Panels slide up and down over the timeline.
        .animation(.spring(response: 0.34, dampingFraction: 0.88), value: panelKey)
        .overlay(alignment: .bottom) {
            if let m = model.message { MessageBanner(text: m).padding(.bottom, 90) }
        }
        .animation(.easeOut(duration: 0.2), value: model.message)
        .onAppear { model.start() }
        .onDisappear { model.leave() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { model.leave() }
        }
        .fullScreenCover(isPresented: $addingClips) {
            PickClipsView(nextLabel: "Add", onBack: { addingClips = false }, onPicked: { items in
                addingClips = false
                model.addClips(items)
            })
        }
        .fileImporter(isPresented: $pickingMusic, allowedContentTypes: [.audio, .mp3, .mpeg4Audio, .wav], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { model.addMusic(url) }
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 0) {
            Button {
                if model.back() {
                    model.close()
                    if !router.path.isEmpty { router.path.removeLast() }
                }
            } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.proIcon(size: 40))
            .accessibilityLabel("Back")
            Text(model.project?.name ?? "").font(.system(size: 17, weight: .semibold)).lineLimit(1)
            Spacer()
            Button("Export") {
                model.flush()
                model.pause()
                router.path.append(.export(projectId))
            }
            .buttonStyle(.pro(.primary, size: .small))
            .disabled(model.project?.clips.isEmpty != false || model.trim != nil || model.recording)
            .padding(.leading, 4)
            .padding(.trailing, 8)
        }
        .foregroundStyle(.white)
        .frame(height: 50)
    }

    // MARK: Editor body

    @ViewBuilder
    private func editor(_ project: Project) -> some View {
        let trim = model.trim
        ZStack {
            PreviewStage(player: model.preview.player,
                         aspect: project.canvasAspect(),
                         texts: trim != nil ? [] : project.texts(at: model.playheadMs),
                         selectedTextId: model.selectedText?.id,
                         timeMs: model.playheadMs,
                         onPlayerViewReady: { model.preview.playerView = $0 },
                         onTextTap: { model.select(.text($0)) },
                         onTextDoubleTap: { model.openText($0) },
                         onTextMove: { id, x, y, s in model.moveText(id, x: x, y: y, size: s) },
                         onTextMoveEnd: model.commitLive)
            if model.busy { ProgressView().tint(Pro.coral).scaleEffect(1.4) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        playRow(project)

        // Timeline and tool row stay put. Tool panels slide up over them (they never push the
        // timeline or the video), like on Android.
        VStack(spacing: 0) {
            TimelineRepresentable(project: project,
                                  playheadMs: model.playheadMs,
                                  selection: model.selection,
                                  thumbnails: model.thumbnails,
                                  thumbVersion: model.thumbVersion,
                                  onScrub: { model.scrub(to: $0, dragging: true) },
                                  onScrubEnd: model.scrubEnd,
                                  onTap: model.select,
                                  onDoubleTap: { if case .text(let id) = $0 { model.openText(id) } },
                                  onHandleBegan: model.beginTimelineHandle,
                                  onHandleChanged: model.dragTimelineHandle,
                                  onHandleEnded: model.endTimelineHandle)
                .frame(height: TimelineRepresentable.height(for: project))
            tools(model.selectedClip)
                .id(model.selectedClipId == nil ? "tools" : "clipTools")
                .transition(.opacity)
        }
        .overlay(alignment: .bottom) {
            if model.panel != .none {
                panel(project)
                    .fixedSize(horizontal: false, vertical: true)
                    .id(panelKey)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .zIndex(1)
    }

    /// Changes when a different panel (or tool row) shows, so it slides in and out.
    private var panelKey: String {
        switch model.panel {
        case .none: return model.selectedClipId == nil ? "tools" : "clipTools"
        default: return "\(model.panel)"
        }
    }

    private func playRow(_ project: Project) -> some View {
        let text: String = {
            if let t = model.trim { return "\(formatPrecise(t.previewMs)) in this clip" }
            if model.recording { return "Recording \(formatPrecise(model.playheadMs - model.recordStartMs))" }
            return "\(formatDuration(model.playheadMs)) / \(formatDuration(project.durationMs))"
        }()
        // Time on the left, play/pause in the middle, undo and redo on the right (near the thumb).
        return ZStack {
            HStack(spacing: 0) {
                Text(text).font(.system(size: 16, weight: .semibold)).monospacedDigit()
                Spacer()
                Button(action: model.undo) {
                    Image(systemName: "arrow.uturn.backward")
                }
                .buttonStyle(.proIcon(size: 40))
                .disabled(!model.undoEnabled)
                .accessibilityLabel("Undo")
                Button(action: model.redo) {
                    Image(systemName: "arrow.uturn.forward")
                }
                .buttonStyle(.proIcon(size: 40))
                .disabled(!(model.canRedo && model.trim == nil))
                .accessibilityLabel("Redo")
            }
            Button(action: model.togglePlay) {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
    }

    // MARK: Bottom: a panel, the clip tools, or the main tools

    private func tools(_ clip: Clip?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(clip != nil ? "Clip selected. Choose a tool below." : "Drag the timeline to move. Tap a clip, text or sound to edit it.")
                .font(.system(size: 13)).foregroundStyle(Pro.dim)
                .padding(.horizontal, 12)
            toolRow(clip)
        }
    }

    @ViewBuilder
    private func panel(_ project: Project) -> some View {
        let clip = model.selectedClip
        switch model.panel {
        case .trim:
            if let d = model.trim { TrimPanel(draft: d, model: model) }
        case .speed:
            if let clip { SpeedPanel(clip: clip, model: model) }
        case .volume:
            if let clip { VolumePanel(clip: clip, model: model) }
        case .filters:
            if let clip { FiltersPanel(clip: clip, model: model) }
        case .adjust:
            if let clip { AdjustPanel(clip: clip, model: model) }
        case .effects:
            if let clip { EffectsPanel(clip: clip, model: model) }
        case .transition:
            TransitionPanel(model: model)
        case .canvas:
            CanvasPanel(current: project.canvas, model: model)
        case .stickers:
            StickersPanel(model: model)
        case .record:
            RecordPanel(model: model)
        case .autoEdit:
            AutoEditPanel(model: model)
        case .text:
            if let t = model.selectedText { TextPanel(item: t, model: model) }
        case .audio:
            if let a = model.selectedAudio { AudioPanel(track: a, model: model) }
        case .none:
            EmptyView()
        }
    }

    private func toolRow(_ clip: Clip?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                if let clip {
                    ToolButton(icon: "xmark", label: "Close") { model.select(nil) }
                    if clip.isImage {
                        ToolButton(icon: "timer", label: "Length") { model.openPanel(.trim) }
                    } else {
                        ToolButton(icon: "crop", label: "Trim") { model.openPanel(.trim) }
                    }
                    ToolButton(icon: "scissors", label: "Split", action: model.splitAtPlayhead)
                    if !clip.isImage {
                        ToolButton(icon: "speedometer", label: "Speed") { model.openPanel(.speed) }
                        ToolButton(icon: "speaker.wave.2", label: "Volume") { model.openPanel(.volume) }
                    }
                    ToolButton(icon: "sparkles", label: "Filters") { model.openPanel(.filters) }
                    ToolButton(icon: "slider.horizontal.3", label: "Adjust") { model.openPanel(.adjust) }
                    ToolButton(icon: "wand.and.stars", label: "Effects") { model.openPanel(.effects) }
                    ToolButton(icon: "arrow.left.arrow.right", label: "Transition") { model.openPanel(.transition) }
                    ToolButton(icon: "rotate.right", label: "Rotate", action: model.rotateSelected)
                    ToolButton(icon: "arrow.left.and.right.righttriangle.left.righttriangle.right", label: "Flip", action: model.flipSelected)
                    ToolButton(icon: "plus.square.on.square", label: "Copy", action: model.duplicateSelected)
                    ToolButton(icon: "chevron.left", label: "Move left") { model.moveSelected(-1) }
                    ToolButton(icon: "chevron.right", label: "Move right") { model.moveSelected(1) }
                    ToolButton(icon: "trash", label: "Delete", action: model.deleteSelected)
                } else {
                    ToolButton(icon: "wand.and.rays", label: "Auto edit") { model.pause(); model.openPanel(.autoEdit) }
                    ToolButton(icon: "plus", label: "Add clips") { model.pause(); addingClips = true }
                    ToolButton(icon: "textformat", label: "Text", action: model.addText)
                    ToolButton(icon: "face.smiling", label: "Stickers") { model.openPanel(.stickers) }
                    ToolButton(icon: "music.note", label: "Music") { model.pause(); pickingMusic = true }
                    ToolButton(icon: "mic", label: "Voiceover") { model.openPanel(.record) }
                    ToolButton(icon: "sparkles", label: "Filters") { model.openPanel(.filters) }
                    ToolButton(icon: "wand.and.stars", label: "Effects") { model.openPanel(.effects) }
                    ToolButton(icon: "aspectratio", label: "Canvas") { model.openPanel(.canvas) }
                    ToolButton(icon: "scissors", label: "Split", action: model.splitAtPlayhead)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .background(Pro.panel, in: UnevenRoundedCorners(radius: 16))
    }
}
