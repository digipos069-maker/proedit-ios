import SwiftUI
import UIKit

private let maxLanes = 2

enum TimelineHandleEdge {
    case left, right
}

/// Row positions in points.
struct TimelineGeometry {
    let textRows: Int
    let audioRows: Int
    let ruler: CGFloat = 18
    var clipTop: CGFloat { ruler + 6 }
    let clipHeight: CGFloat = 50
    let lane: CGFloat = 20
    let laneGap: CGFloat = 4
    var textTop: CGFloat { clipTop + clipHeight + 6 }
    var audioTop: CGFloat { textTop + CGFloat(textRows) * (lane + laneGap) + (textRows > 0 ? 4 : 0) }
    var total: CGFloat { audioTop + CGFloat(audioRows) * (lane + laneGap) + 6 }

    init(project: Project, textLanes: [Int], audioLanes: [Int]) {
        textRows = project.texts.isEmpty ? 0 : (textLanes.max() ?? 0) + 1
        audioRows = project.audio.isEmpty ? 0 : (audioLanes.max() ?? 0) + 1
    }
}

/// SwiftUI wrapper. The timeline itself is a UIKit view: one draw pass, no view per clip, so it
/// stays smooth with many clips.
struct TimelineRepresentable: UIViewRepresentable {
    let project: Project
    let playheadMs: Int64
    let selection: Selection?
    let thumbnails: ThumbnailCache
    let thumbVersion: Int
    let onScrub: (Int64) -> Void
    let onScrubEnd: () -> Void
    let onTap: (Selection?) -> Void
    let onDoubleTap: (Selection?) -> Void
    let onHandleBegan: (Selection, TimelineHandleEdge) -> Void
    let onHandleChanged: (Int64) -> Void
    let onHandleEnded: () -> Void

    static func height(for project: Project) -> CGFloat {
        let (t, a) = TimelineUIView.lanes(project)
        return TimelineGeometry(project: project, textLanes: t, audioLanes: a).total
    }

    func makeUIView(context: Context) -> TimelineUIView { TimelineUIView() }

    func updateUIView(_ v: TimelineUIView, context: Context) {
        v.thumbnails = thumbnails
        v.onScrub = onScrub
        v.onScrubEnd = onScrubEnd
        v.onTap = onTap
        v.onDoubleTap = onDoubleTap
        v.onHandleBegan = onHandleBegan
        v.onHandleChanged = onHandleChanged
        v.onHandleEnded = onHandleEnded
        v.update(project: project, playheadMs: playheadMs, selection: selection)
    }
}

/// The white line in the middle is "now" and never moves: the user drags the content under it.
/// Rows: video clips, then text (purple), then sound (blue).
/// Gestures: drag to scrub, flick to glide, pinch to zoom, tap anything to select it.
final class TimelineUIView: UIView {
    var thumbnails: ThumbnailCache?
    var onScrub: ((Int64) -> Void)?
    var onScrubEnd: (() -> Void)?
    var onTap: ((Selection?) -> Void)?
    var onDoubleTap: ((Selection?) -> Void)?
    var onHandleBegan: ((Selection, TimelineHandleEdge) -> Void)?
    var onHandleChanged: ((Int64) -> Void)?
    var onHandleEnded: (() -> Void)?

    private var activeHandle: (selection: Selection, edge: TimelineHandleEdge)?
    private var handleTotalDx: CGFloat = 0

    private var project = Project(name: "")
    private var playheadMs: Int64 = 0
    private var selection: Selection?
    private var textLanes: [Int] = []
    private var audioLanes: [Int] = []
    private var lanesFor: (texts: [TextItem], audio: [AudioTrack]) = ([], [])

    /// Zoom: points per millisecond.
    private var ptPerMs: CGFloat = 64 / 1000
    private let minPtPerMs: CGFloat = 8 / 1000
    private let maxPtPerMs: CGFloat = 400 / 1000

    /// Where the drag wants the playhead (kept as a float for smooth moves).
    private var target: CGFloat = 0
    private var link: CADisplayLink?
    private var flingVelocity: CGFloat = 0
    private var lastFrame: CFTimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))))
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
        single.require(toFail: double)
        addGestureRecognizer(double)
        addGestureRecognizer(single)
        isAccessibilityElement = true
        accessibilityLabel = "Timeline. Drag to move, pinch to zoom."
    }

    required init?(coder: NSCoder) { fatalError() }

    static func lanes(_ p: Project) -> ([Int], [Int]) {
        (packLanes(p.texts, start: { $0.startMs }, end: { $0.endMs }).map { min($0, maxLanes - 1) },
         packLanes(p.audio, start: { $0.offsetMs }, end: { $0.timelineEndMs }).map { min($0, maxLanes - 1) })
    }

    func update(project: Project, playheadMs: Int64, selection: Selection?) {
        self.project = project
        self.playheadMs = playheadMs
        self.selection = selection
        if lanesFor.texts != project.texts || lanesFor.audio != project.audio {
            (textLanes, audioLanes) = Self.lanes(project)
            lanesFor = (project.texts, project.audio)
        }
        setNeedsDisplay()
    }

    private var geo: TimelineGeometry { TimelineGeometry(project: project, textLanes: textLanes, audioLanes: audioLanes) }

    // MARK: Gestures

    @objc private func pan(_ g: UIPanGestureRecognizer) {
        let total = CGFloat(project.durationMs)
        switch g.state {
        case .began:
            stopFling()
            if let hit = hitTestHandle(at: g.location(in: self)) {
                activeHandle = hit
                handleTotalDx = 0
                onHandleBegan?(hit.selection, hit.edge)
            } else {
                activeHandle = nil
                target = CGFloat(playheadMs)
            }
        case .changed:
            let dx = g.translation(in: self).x
            g.setTranslation(.zero, in: self)
            if activeHandle != nil {
                handleTotalDx += dx
                onHandleChanged?(Int64((handleTotalDx / ptPerMs).rounded()))
            } else {
                target = (target - dx / ptPerMs).clamped(0, total)
                onScrub?(Int64(target))
            }
        case .ended:
            if activeHandle != nil {
                activeHandle = nil
                onHandleEnded?()
            } else {
                let vx = g.velocity(in: self).x
                if abs(vx) > 400 { startFling(vx) } else { onScrubEnd?() }
            }
        case .cancelled, .failed:
            if activeHandle != nil {
                activeHandle = nil
                onHandleEnded?()
            } else {
                onScrubEnd?()
            }
        default: break
        }
    }

    private func hitTestHandle(at p: CGPoint) -> (selection: Selection, edge: TimelineHandleEdge)? {
        guard let selection else { return nil }
        let g = geo
        let centerX = bounds.width / 2
        func xOf(_ t: Int64) -> CGFloat { centerX + CGFloat(t - playheadMs) * ptPerMs }
        let slop: CGFloat = 22

        func pickEdge(x0: CGFloat, x1: CGFloat) -> TimelineHandleEdge? {
            let dLeft = abs(p.x - x0)
            let dRight = abs(p.x - x1)
            if dLeft > slop && dRight > slop { return nil }
            return dLeft <= dRight ? .left : .right
        }

        switch selection {
        case .clip(let id):
            guard p.y >= g.clipTop && p.y <= g.clipTop + g.clipHeight else { return nil }
            var acc: Int64 = 0
            for c in project.clips {
                let x0 = xOf(acc) + 1
                let x1 = xOf(acc + c.durationMs) - 1
                acc += c.durationMs
                if c.id == id, let edge = pickEdge(x0: x0, x1: x1) {
                    return (selection, edge)
                }
            }
        case .text(let id):
            guard let i = project.texts.firstIndex(where: { $0.id == id }) else { return nil }
            let y = g.textTop + CGFloat(textLanes[safe: i] ?? 0) * (g.lane + g.laneGap)
            guard p.y >= y - 4 && p.y <= y + g.lane + 4 else { return nil }
            let t = project.texts[i]
            if let edge = pickEdge(x0: xOf(t.startMs), x1: xOf(t.endMs)) {
                return (selection, edge)
            }
        case .audio(let id):
            guard let i = project.audio.firstIndex(where: { $0.id == id }) else { return nil }
            let y = g.audioTop + CGFloat(audioLanes[safe: i] ?? 0) * (g.lane + g.laneGap)
            guard p.y >= y - 4 && p.y <= y + g.lane + 4 else { return nil }
            let a = project.audio[i]
            if let edge = pickEdge(x0: xOf(a.offsetMs), x1: xOf(a.timelineEndMs)) {
                return (selection, edge)
            }
        }
        return nil
    }

    private func startFling(_ v: CGFloat) {
        flingVelocity = v
        lastFrame = CACurrentMediaTime()
        let l = CADisplayLink(target: self, selector: #selector(flingStep))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func flingStep() {
        let now = CACurrentMediaTime()
        let dt = CGFloat(now - lastFrame)
        lastFrame = now
        let total = CGFloat(project.durationMs)
        target = (target - flingVelocity * dt / ptPerMs).clamped(0, total)
        onScrub?(Int64(target))
        flingVelocity *= pow(0.02, dt) // glide that slows down smoothly
        if abs(flingVelocity) < 30 || target <= 0 || target >= total {
            stopFling()
            onScrubEnd?()
        }
    }

    private func stopFling() {
        link?.invalidate()
        link = nil
    }

    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        if g.state == .changed {
            ptPerMs = (ptPerMs * g.scale).clamped(minPtPerMs, maxPtPerMs)
            g.scale = 1
            setNeedsDisplay()
        }
    }

    @objc private func tap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        let t = Int64(CGFloat(playheadMs) + (p.x - bounds.width / 2) / ptPerMs)
        onTap?(hitTest(t: t, y: p.y))
    }

    /// Double tap on a title in the text row opens the Text tool.
    @objc private func doubleTap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        let t = Int64(CGFloat(playheadMs) + (p.x - bounds.width / 2) / ptPerMs)
        let hit = hitTest(t: t, y: p.y)
        if case .text = hit { onDoubleTap?(hit) } else { onTap?(hit) }
    }

    private func hitTest(t: Int64, y: CGFloat) -> Selection? {
        let g = geo
        if y >= g.clipTop && y < g.clipTop + g.clipHeight {
            var acc: Int64 = 0
            for c in project.clips {
                if t >= acc && t < acc + c.durationMs { return .clip(c.id) }
                acc += c.durationMs
            }
            return nil
        }
        func lane(_ top: CGFloat) -> Int? {
            let rel = y - top
            if rel < 0 { return nil }
            let l = Int(rel / (g.lane + g.laneGap))
            return rel - CGFloat(l) * (g.lane + g.laneGap) <= g.lane ? l : nil
        }
        if let l = lane(g.textTop),
           let i = project.texts.indices.last(where: { textLanes[$0] == l && t >= project.texts[$0].startMs && t < project.texts[$0].endMs }) {
            return .text(project.texts[i].id)
        }
        if let l = lane(g.audioTop),
           let i = project.audio.indices.last(where: { audioLanes[$0] == l && t >= project.audio[$0].offsetMs && t < project.audio[$0].timelineEndMs }) {
            return .audio(project.audio[i].id)
        }
        return nil
    }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let g = geo
        let centerX = bounds.width / 2
        let scale = ptPerMs
        func xOf(_ t: Int64) -> CGFloat { centerX + CGFloat(t - playheadMs) * scale }

        drawRuler(ctx, g: g, xOf: xOf)

        // Video clips.
        let top = g.clipTop, h = g.clipHeight, gap: CGFloat = 2
        let tileW = h * 16 / 9
        var acc: Int64 = 0
        let selectedClip: String? = { if case .clip(let id) = selection { return id }; return nil }()
        for (index, clip) in project.clips.enumerated() {
            let x0 = xOf(acc) + gap / 2
            let x1 = xOf(acc + clip.durationMs) - gap / 2
            acc += clip.durationMs
            if x1 < 0 || x0 > bounds.width || x1 <= x0 { continue }
            let r = CGRect(x: x0, y: top, width: x1 - x0, height: h)
            let path = UIBezierPath(roundedRect: r, cornerRadius: 8)
            ctx.saveGState()
            path.addClip()
            Pro.UI.panelRaised.setFill()
            ctx.fill(r)
            let tileMs = tileW / scale
            let step = Self.quantStep(tileMs)
            var i = max(0, Int(floor((0 - x0) / tileW)))
            while true {
                let tx = x0 + CGFloat(i) * tileW
                if tx > min(x1, bounds.width) { break }
                let srcMs = clip.sourceTime(at: Int64((CGFloat(i) * tileW + tileW / 2) / scale))
                if let img = thumbnails?.get(clip.uri, ms: (srcMs / step) * step, isImage: clip.isImage) {
                    Self.drawThumb(img, in: CGRect(x: tx, y: top, width: tileW + 0.5, height: h))
                }
                i += 1
            }
            var badges: [String] = []
            if clip.speed != 1 { badges.append(formatSpeed(clip.speed)) }
            if clip.volume == 0 && !clip.isImage { badges.append("Muted") }
            if clip.hasEffect { badges.append("FX") }
            if !badges.isEmpty { drawChip(badges.joined(separator: "  "), at: CGPoint(x: x0 + 4, y: top + 4), maxW: x1 - x0 - 8) }
            ctx.restoreGState()

            if clip.id == selectedClip {
                drawSelectionHandles(in: r, handleW: 12, cornerRadius: 8, borderWidth: 3)
            }
            // Transition marker on the cut before this clip.
            if index > 0 && clip.transitionIn != .none {
                let s: CGFloat = 14, cx = x0 - gap / 2, cy = top + h / 2
                UIColor.white.setFill()
                UIBezierPath(roundedRect: CGRect(x: cx - s / 2, y: cy - s / 2, width: s, height: s), cornerRadius: 4).fill()
                Pro.UI.black.setFill()
                UIBezierPath(roundedRect: CGRect(x: cx - s / 4, y: cy - s / 4, width: s / 2, height: s / 2), cornerRadius: 2).fill()
            }
        }

        // Text rows.
        for (i, t) in project.texts.enumerated() {
            let y = g.textTop + CGFloat(textLanes[safe: i] ?? 0) * (g.lane + g.laneGap)
            let selected = selection == .text(t.id)
            let label = t.isSticker ? t.text : "T  " + (t.text.split(separator: "\n").first.map(String.init) ?? "")
            drawItem(x0: xOf(t.startMs), x1: xOf(t.endMs), top: y, h: g.lane, color: Pro.UI.text, label: label, selected: selected)
        }

        // Sound rows.
        for (i, a) in project.audio.enumerated() {
            let y = g.audioTop + CGFloat(audioLanes[safe: i] ?? 0) * (g.lane + g.laneGap)
            let selected = selection == .audio(a.id)
            let voice = a.kind == .voice
            drawItem(x0: xOf(a.offsetMs), x1: xOf(a.timelineEndMs), top: y, h: g.lane,
                     color: voice ? Pro.UI.voice : Pro.UI.blue, label: (voice ? "Mic  " : "♫  ") + a.name, selected: selected)
        }

        // The "now" line.
        UIColor.white.setFill()
        ctx.fill(CGRect(x: centerX - 1, y: g.ruler, width: 2, height: bounds.height - g.ruler))
        ctx.fillEllipse(in: CGRect(x: centerX - 4, y: g.ruler - 4, width: 8, height: 8))
    }

    private func drawItem(x0: CGFloat, x1: CGFloat, top: CGFloat, h: CGFloat, color: UIColor, label: String, selected: Bool) {
        if x1 < 0 || x0 > bounds.width { return }
        let w = max(4, x1 - x0)
        let r = CGRect(x: x0, y: top, width: w, height: h)
        color.withAlphaComponent(0.85).setFill()
        UIBezierPath(roundedRect: r, cornerRadius: 6).fill()
        if selected {
            drawSelectionHandles(in: r, handleW: 9, cornerRadius: 6, borderWidth: 2)
        }
        let textLeft = max(x0, 0) + (selected ? 12 : 6)
        let maxW = x1 - textLeft - (selected ? 12 : 4)
        if maxW > 12 {
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: UIColor.white]
            let s = NSAttributedString(string: label, attributes: attrs)
            let size = s.size()
            UIGraphicsGetCurrentContext()?.saveGState()
            UIRectClip(r)
            s.draw(with: CGRect(x: textLeft, y: top + (h - size.height) / 2, width: maxW, height: size.height),
                   options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin], context: nil)
            UIGraphicsGetCurrentContext()?.restoreGState()
        }
    }

    /// CapCut-style white left/right trim handles with a dark grip line and connecting border.
    private func drawSelectionHandles(in r: CGRect, handleW: CGFloat, cornerRadius: CGFloat, borderWidth: CGFloat) {
        let hw = min(handleW, r.width / 2)
        UIColor.white.setStroke()
        let border = UIBezierPath(roundedRect: r.insetBy(dx: borderWidth / 2, dy: borderWidth / 2), cornerRadius: cornerRadius)
        border.lineWidth = borderWidth
        border.stroke()

        let leftRect = CGRect(x: r.minX, y: r.minY, width: hw, height: r.height)
        let rightRect = CGRect(x: r.maxX - hw, y: r.minY, width: hw, height: r.height)
        UIColor.white.setFill()
        UIBezierPath(roundedRect: leftRect, byRoundingCorners: [.topLeft, .bottomLeft], cornerRadii: CGSize(width: cornerRadius, height: cornerRadius)).fill()
        UIBezierPath(roundedRect: rightRect, byRoundingCorners: [.topRight, .bottomRight], cornerRadii: CGSize(width: cornerRadius, height: cornerRadius)).fill()

        if hw >= 6 {
            Pro.UI.black.withAlphaComponent(0.75).setFill()
            let gripH = r.height * 0.44
            let gripY = r.midY - gripH / 2
            UIBezierPath(roundedRect: CGRect(x: leftRect.midX - 1, y: gripY, width: 2, height: gripH), cornerRadius: 1).fill()
            UIBezierPath(roundedRect: CGRect(x: rightRect.midX - 1, y: gripY, width: 2, height: gripH), cornerRadius: 1).fill()
        }
    }

    private func drawChip(_ text: String, at p: CGPoint, maxW: CGFloat) {
        if maxW < 16 { return }
        let s = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: UIColor.white])
        let size = s.size()
        let w = min(size.width, maxW - 8)
        UIColor.black.withAlphaComponent(0.6).setFill()
        UIBezierPath(roundedRect: CGRect(x: p.x, y: p.y, width: w + 8, height: size.height + 4), cornerRadius: 4).fill()
        s.draw(with: CGRect(x: p.x + 4, y: p.y + 2, width: w, height: size.height), options: [.truncatesLastVisibleLine], context: nil)
    }

    private func drawRuler(_ ctx: CGContext, g: TimelineGeometry, xOf: (Int64) -> CGFloat) {
        let minGap: CGFloat = 64
        let stepsSec: [Int64] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        let stepMs = (stepsSec.first { CGFloat($0 * 1000) * ptPerMs >= minGap } ?? 1200) * 1000
        let firstVisible = max(0, Int64(-xOf(0) / ptPerMs) / stepMs * stepMs)
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 10), .foregroundColor: Pro.UI.dim]
        Pro.UI.dim.setFill()
        var t = firstVisible
        while t <= project.durationMs {
            let x = xOf(t)
            if x > bounds.width { break }
            if x >= -minGap {
                ctx.fill(CGRect(x: x, y: g.ruler - 5, width: 1, height: 5))
                NSAttributedString(string: formatDuration(t), attributes: attrs).draw(at: CGPoint(x: x + 3, y: 0))
            }
            t += stepMs
        }
    }

    /// Snap thumbnail times so nearby tiles share one picture and zooming reuses the cache.
    static func quantStep(_ tileMs: CGFloat) -> Int64 {
        let steps: [Int64] = [250, 500, 1000, 2000, 5000, 10_000, 30_000, 60_000]
        return steps.first { CGFloat($0) >= tileMs } ?? 120_000
    }

    /// Center-crop a frame into a tile.
    static func drawThumb(_ img: UIImage, in r: CGRect) {
        let iw = img.size.width, ih = img.size.height
        guard iw > 0, ih > 0 else { return }
        let s = max(r.width / iw, r.height / ih)
        let w = iw * s, h = ih * s
        UIGraphicsGetCurrentContext()?.saveGState()
        UIRectClip(r)
        img.draw(in: CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h))
        UIGraphicsGetCurrentContext()?.restoreGState()
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
