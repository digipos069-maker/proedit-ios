import AVFoundation
import CoreImage
import SwiftUI
import UIKit

// MARK: Shared pieces: every panel looks and works the same

/// Every tool popup: a slim header (optional tabs on the left, a small Done check on the right),
/// then the tool. No title text. The content scrolls if it is taller than `maxBody`.
struct PanelScaffold<Header: View, Content: View>: View {
    /// Read by VoiceOver only.
    let title: String
    let onDone: () -> Void
    let header: () -> Header
    let content: () -> Content
    var maxBody: CGFloat = 320

    init(title: String, onDone: @escaping () -> Void, maxBody: CGFloat = 320,
         @ViewBuilder header: @escaping () -> Header,
         @ViewBuilder content: @escaping () -> Content) {
        self.maxBody = maxBody
        self.title = title
        self.onDone = onDone
        self.header = header
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) { header() }
                }
                DoneButton(action: onDone)
            }
            .frame(height: 36)
            BoundedBody(maxHeight: maxBody) {
                VStack(alignment: .leading, spacing: 6) { content() }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Pro.panel, in: UnevenRoundedCorners(radius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

extension PanelScaffold where Header == EmptyView {
    init(title: String, onDone: @escaping () -> Void, maxBody: CGFloat = 320, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, onDone: onDone, maxBody: maxBody, header: { EmptyView() }, content: content)
    }
}

/// Shows its content at its natural height, but never taller than `maxHeight`; then it scrolls.
/// (Keeps tall tools, like the sticker grid, from covering the whole screen.)
struct BoundedBody<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView(.vertical, showsIndicators: height > maxHeight) {
            content()
                .background(GeometryReader { g in
                    Color.clear.preference(key: BodyHeightKey.self, value: g.size.height)
                })
        }
        .scrollDisabled(height <= maxHeight)
        .frame(height: min(max(height, 1), maxHeight))
        .onPreferenceChange(BodyHeightKey.self) { height = $0 }
    }
}

private struct BodyHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A tab in a popup header (Video effects / Body effects, Brightness / Contrast...).
struct HeaderTab: View {
    let label: String
    let selected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            Text(label)
                .font(.system(size: 13, weight: selected ? .bold : .regular))
                .foregroundStyle(selected ? Color.black : .white)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(selected ? Color.white : Pro.panelRaised, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Done: a small green check on a 32 point circle, no words.
struct DoneButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "checkmark")
        }
        .buttonStyle(.proIcon(size: 32, fill: Pro.green, iconColor: .black))
        .accessibilityLabel("Done")
    }
}

/// Rounded top corners only.
struct UnevenRoundedCorners: Shape {
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: rect, byRoundingCorners: [.topLeft, .topRight],
                          cornerRadii: CGSize(width: radius, height: radius)).cgPath)
    }
}

struct Choice: View {
    let label: String
    let selected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            Text(label)
                .font(.system(size: 15, weight: selected ? .bold : .regular))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(selected ? Pro.yellow.opacity(0.18) : Pro.panelRaised, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Pro.yellow : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
    }
}

struct ChoiceRow<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) { content() }.padding(.vertical, 2)
        }
    }
}

/// A labelled slider. `onChange` runs while dragging (live preview); `onDone` when the finger lifts.
struct LabeledSlider: View {
    let label: String
    let valueText: String
    let value: Float
    let range: ClosedRange<Float>
    let onChange: (Float) -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(label).foregroundStyle(Pro.dim)
                Spacer()
                Text(valueText).fontWeight(.semibold).monospacedDigit()
            }
            .font(.system(size: 13))
            SlideLine(value: value, range: range, onChange: onChange, onDone: onDone)
        }
    }
}

struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Pro.dim).padding(.vertical, 2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private func pct(_ v: Float) -> String { "\(Int((v * 100).rounded()))%" }

// MARK: Speed (or photo length)

struct SpeedPanel: View {
    let clip: Clip
    @ObservedObject var model: EditorModel

    var body: some View {
        if clip.isImage {
            PanelScaffold(title: "Photo length", onDone: model.closePanel) {
                LabeledSlider(label: "How long the photo shows", valueText: formatPrecise(clip.durationMs),
                              value: Float(clip.durationMs) / 1000, range: 0.5...20,
                              onChange: { model.setImageLengthLive(Int64($0 * 1000)) }, onDone: model.commitLive)
            }
        } else {
            PanelScaffold(title: "Speed", onDone: model.closePanel) {
                ChoiceRow {
                    ForEach([Float(0.25), 0.5, 1, 1.5, 2, 3, 4], id: \.self) { s in
                        Choice(label: formatSpeed(s), selected: clip.speed == s) {
                            model.setSpeedLive(s)
                            model.commitLive()
                        }
                    }
                }
                LabeledSlider(label: "Speed", valueText: String(format: "%.2fx", clip.speed), value: clip.speed,
                              range: minSpeed...maxSpeed, onChange: model.setSpeedLive, onDone: model.commitLive)
                Hint("Slow motion below 1x, fast forward above. Voices keep their normal pitch.")
            }
        }
    }
}

// MARK: Volume

struct VolumePanel: View {
    let clip: Clip
    @ObservedObject var model: EditorModel

    var body: some View {
        PanelScaffold(title: "Volume", onDone: model.closePanel) {
            LabeledSlider(label: "Clip sound", valueText: pct(clip.volume), value: clip.volume, range: 0...2,
                          onChange: model.setVolumeLive, onDone: model.commitLive)
            Choice(label: clip.volume == 0 ? "Sound off" : "Mute", selected: clip.volume == 0, onTap: model.toggleMute)
            Hint("Above 100% the clip plays louder, up to twice as loud.")
        }
    }
}

// MARK: Filters

struct FiltersPanel: View {
    let clip: Clip
    @ObservedObject var model: EditorModel
    @State private var looks: [FilterPreset: UIImage] = [:]

    var body: some View {
        PanelScaffold(title: "Filters", onDone: model.closePanel) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(FilterPreset.allCases) { preset in
                        let selected = clip.color.preset == preset
                        Button {
                            var c = clip.color
                            if c.preset != preset { c.strength = 0.8 }
                            c.preset = preset
                            model.setColorLive(c)
                            model.commitLive()
                        } label: {
                            VStack(spacing: 4) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 12).fill(Pro.panelRaised)
                                    if let img = looks[preset] { Image(uiImage: img).resizable().scaledToFill() }
                                }
                                .frame(width: 64, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Pro.yellow : .clear, lineWidth: 2.5))
                                Text(preset.label).font(.system(size: 12, weight: selected ? .bold : .regular)).foregroundStyle(.white)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if clip.color.preset != .original {
                LabeledSlider(label: "Strength", valueText: pct(clip.color.strength), value: clip.color.strength, range: 0...1,
                              onChange: { v in var c = clip.color; c.strength = v; model.setColorLive(c) }, onDone: model.commitLive)
            }
            Button("Use on all clips", action: model.colorOnAllClips).buttonStyle(.pro(.secondary, size: .small))
        }
        .task(id: clip.uri) { await makeLooks() }
    }

    /// Each look on a small frame of this clip, made with the same color math as the video.
    private func makeLooks() async {
        var base: CGImage?
        if clip.isImage {
            base = await MediaLibrary.shared.image(for: clip.uri, maxSide: 200)
        } else if let asset = await MediaLibrary.shared.asset(for: clip.uri) {
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 200, height: 200)
            base = try? await gen.image(at: cmTime(clip.startMs)).image
        }
        guard let base else { return }
        let src = CIImage(cgImage: base)
        var out: [FilterPreset: UIImage] = [:]
        for p in FilterPreset.allCases {
            let m = ColorMath.forSettings(ColorSettings(preset: p, strength: 1))
            let img = ColorMath.apply(m, to: src)
            if let cg = ProCompositor.ciContext.createCGImage(img, from: src.extent) { out[p] = UIImage(cgImage: cg) }
        }
        looks = out
    }
}

// MARK: Adjust

private enum AdjustKind: String, CaseIterable { case brightness = "Brightness", contrast = "Contrast", saturation = "Saturation", warmth = "Warmth" }

struct AdjustPanel: View {
    let clip: Clip
    @ObservedObject var model: EditorModel
    @State private var kind: AdjustKind = .brightness

    var body: some View {
        let c = clip.color
        let value: Float = {
            switch kind {
            case .brightness: return c.brightness
            case .contrast: return c.contrast
            case .saturation: return c.saturation
            case .warmth: return c.warmth
            }
        }()
        PanelScaffold(title: "Adjust", onDone: model.closePanel, header: {
            ForEach(AdjustKind.allCases, id: \.self) { k in HeaderTab(label: k.rawValue, selected: k == kind) { kind = k } }
        }) {
            LabeledSlider(label: kind.rawValue, valueText: "\(Int((value * 100).rounded()))", value: value, range: -1...1,
                          onChange: { v in
                              var n = c
                              switch kind {
                              case .brightness: n.brightness = v
                              case .contrast: n.contrast = v
                              case .saturation: n.saturation = v
                              case .warmth: n.warmth = v
                              }
                              model.setColorLive(n)
                          }, onDone: model.commitLive)
            HStack(spacing: 8) {
                Button("Reset") {
                    var n = c
                    n.brightness = 0; n.contrast = 0; n.saturation = 0; n.warmth = 0
                    model.setColorLive(n)
                    model.commitLive()
                }
                .buttonStyle(.pro(.secondary, size: .small))
                Button("Use on all clips", action: model.colorOnAllClips).buttonStyle(.pro(.secondary, size: .small))
            }
        }
    }
}

// MARK: Effects

private enum EffectsTab: String, CaseIterable { case video = "Video effects", body = "Body effects" }

struct EffectsPanel: View {
    let clip: Clip
    @ObservedObject var model: EditorModel
    @State private var tab: EffectsTab = .video

    var body: some View {
        PanelScaffold(title: "Effects", onDone: model.closePanel, header: {
            ForEach(EffectsTab.allCases, id: \.self) { t in
                HeaderTab(label: t.rawValue, selected: t == tab) {
                    withAnimation(.easeInOut(duration: 0.2)) { tab = t }
                }
            }
        }) {
            Group {
                switch tab {
                case .video:
                    HStack(spacing: 10) {
                        ForEach(VideoEffectId.allCases) { e in
                            EffectTile(icon: e.icon, label: e.label, selected: clip.videoEffect == e) {
                                model.setVideoEffectLive(e)
                                model.commitLive()
                            }
                        }
                    }
                case .body:
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(BodyEffectId.allCases) { e in
                                EffectTile(icon: e.icon, label: e.label, selected: clip.bodyEffect == e) {
                                    model.setBodyEffectLive(e)
                                    model.commitLive()
                                }
                            }
                        }
                    }
                }
            }
            .transition(.opacity)
            .id(tab)
            if clip.hasEffect {
                LabeledSlider(label: "Strength", valueText: pct(clip.effectStrength), value: clip.effectStrength, range: 0...1,
                              onChange: model.setEffectStrengthLive, onDone: model.commitLive)
            }
            HStack(spacing: 8) {
                Button("Use on all clips", action: model.effectsOnAllClips).buttonStyle(.pro(.secondary, size: .small))
            }
            Hint(tab == .video
                 ? "Zoom in moves slowly closer. Shake looks like a moving camera."
                 : "ProEdit finds the person in each frame for blur, color pop, neon outline, clone, and mosaic background.")
        }
    }
}

private struct EffectTile: View {
    let icon: String
    let label: String
    let selected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 24))
                    .frame(width: 64, height: 56)
                    .background(selected ? Pro.yellow.opacity(0.18) : Pro.panelRaised, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Pro.yellow : .clear, lineWidth: 2.5))
                Text(label).font(.system(size: 12, weight: selected ? .bold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: selected)
    }
}

// MARK: Transition

struct TransitionPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        PanelScaffold(title: "Transition", onDone: model.closePanel) {
            if let target = model.transitionTargetIndex(), let p = model.project {
                let current = p.clips[target].transitionIn
                Hint("Between clip \(target) and clip \(target + 1)")
                ChoiceRow {
                    ForEach(Transition.allCases) { t in Choice(label: t.label, selected: t == current) { model.setTransition(t) } }
                }
                Button("Use between all clips") { model.transitionOnAll(current) }.buttonStyle(.pro(.secondary, size: .small))
            } else {
                Hint("Add another clip first. A transition goes between two clips.")
            }
        }
    }
}

// MARK: Canvas

struct CanvasPanel: View {
    let current: CanvasRatio
    @ObservedObject var model: EditorModel

    var body: some View {
        PanelScaffold(title: "Canvas", onDone: model.closePanel) {
            Hint("The shape of your video. 9:16 fits phone stories, 16:9 fits YouTube, 1:1 and 4:5 fit feeds.")
            ChoiceRow {
                ForEach(CanvasRatio.allCases) { r in
                    let on = r == current
                    Button { model.setCanvas(r) } label: {
                        VStack(spacing: 4) {
                            let box: CGSize = {
                                if r == .original { return CGSize(width: 28, height: 28) }
                                let s = 36 / CGFloat(max(r.parts.w, r.parts.h))
                                return CGSize(width: CGFloat(r.parts.w) * s, height: CGFloat(r.parts.h) * s)
                            }()
                            RoundedRectangle(cornerRadius: 4).stroke(on ? Pro.yellow : .white, lineWidth: 2)
                                .frame(width: box.width, height: box.height)
                                .frame(width: 48, height: 48)
                            Text(r.label).font(.system(size: 12, weight: on ? .bold : .regular)).foregroundStyle(.white)
                        }
                        .padding(.horizontal, 2)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: Stickers

private let stickers = [
    "😀", "😂", "😍", "🥰", "😎", "🤩", "😮", "😢", "😡", "👍", "👏", "🙏",
    "❤️", "🔥", "✨", "🎉", "🎂", "🎁", "⭐", "💯", "✅", "📍", "🌴", "🏖️",
    "☀️", "🌙", "🌧️", "🍜", "☕", "🍰", "⚽", "🎵", "📸", "✈️", "🚗", "🏠",
]

struct StickersPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        PanelScaffold(title: "Stickers", onDone: model.closePanel, maxBody: 220) {
            Hint("Tap one to add it at the white line. Drag it on the video to move, pinch to resize.")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 0)], spacing: 0) {
                    ForEach(stickers, id: \.self) { s in
                        Button { model.addSticker(s) } label: {
                            Text(s).font(.system(size: 30)).frame(width: 52, height: 52)
                        }
                        .buttonStyle(.plain)
                    }
            }
        }
    }
}

// MARK: Voiceover

struct RecordPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        PanelScaffold(title: "Voiceover", onDone: model.closePanel) {
            VStack(spacing: 8) {
                Button { model.recording ? model.stopRecording() : model.record() } label: {
                    ZStack {
                        Circle().fill(model.recording ? Color.white : Pro.coral)
                        if model.recording {
                            RoundedRectangle(cornerRadius: 6).fill(Pro.coral).frame(width: 30, height: 30)
                        } else {
                            Circle().fill(Color.white).frame(width: 36, height: 36)
                        }
                    }
                    .frame(width: 84, height: 84)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.recording ? "Stop recording" : "Record")
                Text(model.recording ? "Recording  \(formatPrecise(model.playheadMs - model.recordStartMs))" : "Tap to record").bold()
                Hint(model.recording
                     ? "Tap again to stop. The video plays without sound so the mic only hears you."
                     : "Recording starts at the white line while the video plays. Headphones help.")
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        }
    }
}
