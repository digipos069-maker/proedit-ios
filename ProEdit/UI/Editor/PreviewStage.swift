import AVFoundation
import SwiftUI
import UIKit

/// AVPlayerLayer in a view.
final class PlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private var holdSnapshot: UIView?

    /// Freeze the current displayed frame while AVPlayer swaps items and seeks.
    func freezeFrame() {
        guard holdSnapshot == nil, playerLayer.isReadyForDisplay,
              let snap = snapshotView(afterScreenUpdates: false) else { return }
        snap.frame = bounds
        snap.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(snap)
        holdSnapshot = snap
    }

    /// Remove the frozen frame once the new item is ready to display.
    func unfreezeFrame() {
        holdSnapshot?.removeFromSuperview()
        holdSnapshot = nil
    }
}

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    var onViewReady: ((PlayerUIView) -> Void)? = nil

    func makeUIView(context: Context) -> PlayerUIView {
        let v = PlayerUIView()
        v.backgroundColor = .black
        v.playerLayer.videoGravity = .resizeAspect
        v.playerLayer.player = player
        onViewReady?(v)
        return v
    }

    func updateUIView(_ v: PlayerUIView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
        onViewReady?(v)
    }
}

/// The preview: the finished frame (already in the canvas shape, with looks, rotation and fades)
/// and titles and stickers on top. Drag a title to move it, pinch to resize it.
/// The titles are the same pictures export draws, so what you see is what you save.
struct PreviewStage: View {
    let player: AVPlayer
    let aspect: CGFloat
    let texts: [TextItem]
    let selectedTextId: String?
    /// Timeline time, so captions animate in the preview the same way export draws them.
    var timeMs: Int64 = 0
    var onPlayerViewReady: ((PlayerUIView) -> Void)? = nil
    let onTextTap: (String) -> Void
    let onTextDoubleTap: (String) -> Void
    let onTextMove: (String, Float, Float, Float) -> Void
    let onTextMoveEnd: () -> Void

    var body: some View {
        GeometryReader { outer in
            let size = fit(aspect: aspect, in: outer.size)
            ZStack {
                PlayerLayerView(player: player, onViewReady: onPlayerViewReady)
                ForEach(texts) { t in
                    PositionedText(item: t, frame: size, selected: t.id == selectedTextId, timeMs: timeMs,
                                   onTap: onTextTap, onDoubleTap: onTextDoubleTap, onMove: onTextMove, onMoveEnd: onTextMoveEnd)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .position(x: outer.size.width / 2, y: outer.size.height / 2)
        }
    }

    private func fit(aspect: CGFloat, in s: CGSize) -> CGSize {
        guard s.width > 0, s.height > 0 else { return .zero }
        if s.width / s.height > aspect { return CGSize(width: s.height * aspect, height: s.height) }
        return CGSize(width: s.width, height: s.width / aspect)
    }
}

private struct PositionedText: View {
    let item: TextItem
    let frame: CGSize
    let selected: Bool
    var timeMs: Int64 = 0
    let onTap: (String) -> Void
    let onDoubleTap: (String) -> Void
    let onMove: (String, Float, Float, Float) -> Void
    let onMoveEnd: () -> Void

    /// While a finger is down the text moves only here, on screen. The project is changed once,
    /// when the finger lifts. That keeps the drag smooth and stops a second copy from showing.
    @State private var drag: CGSize = .zero
    @State private var pinch: CGFloat = 1
    @State private var active = false
    // Drag and pinch can end at different times. These remember what was already saved,
    // so the finger that is still down does not move the text twice.
    @State private var dragging = false
    @State private var lastDrag: CGSize = .zero
    @State private var savedDrag: CGSize = .zero
    @State private var pinching = false
    @State private var lastPinch: CGFloat = 1
    @State private var savedPinch: CGFloat = 1
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if let img = TextRenderer.image(for: item, frame: frame, scale: displayScale) {
            let pos = livePosition
            // The selected title stays still so it is easy to grab.
            let anim = (selected || active) ? (alpha: Float(1), scale: Float(1), rise: Float(0)) : item.animationState(atMs: timeMs)
            Image(uiImage: img)
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 4).stroke(Pro.yellow, lineWidth: 1.5 / pinch)
                            .padding(img.size.height * 0.12)
                    }
                }
                .scaleEffect(pinch * CGFloat(anim.scale))
                .opacity(Double(anim.alpha))
                .offset(y: -CGFloat(anim.rise) * frame.height)
                .contentShape(Rectangle())
                .gesture(dragGesture.simultaneously(with: pinchGesture))
                // Double tap opens the Text tool; one tap only selects.
                .onTapGesture(count: 2) { onDoubleTap(item.id) }
                .onTapGesture { onTap(item.id) }
                .position(x: pos.x, y: pos.y)
                // Follow the finger exactly, with no animation lag.
                .transaction { $0.animation = nil }
        }
    }

    private var livePosition: CGPoint {
        let p = clampedXY
        return CGPoint(x: CGFloat(p.x) * frame.width, y: CGFloat(p.y) * frame.height)
    }

    private var clampedXY: (x: Float, y: Float) {
        guard frame.width > 0, frame.height > 0 else { return (item.x, item.y) }
        let x = (item.x + Float(drag.width / frame.width)).clamped(0.02, 0.98)
        let y = (item.y + Float(drag.height / frame.height)).clamped(0.02, 0.98)
        return (x, y)
    }

    private var liveSize: Float { (item.size * Float(pinch)).clamped(0.02, 0.4) }

    private func begin() {
        if !active {
            active = true
            if !selected { onTap(item.id) }
        }
    }

    private func finish() {
        // Wait until both fingers are done, then save once.
        let p = clampedXY
        let size = liveSize
        onMove(item.id, p.x, p.y, size)
        onMoveEnd()
        var t = Transaction()
        t.animation = nil
        withTransaction(t) {
            drag = .zero
            pinch = 1
        }
        savedDrag = dragging ? lastDrag : .zero
        savedPinch = pinching ? lastPinch : 1
        active = false
    }

    private var dragGesture: some Gesture {
        // Global space: the text moves under the finger, so local space would make it shake.
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { v in
                begin()
                dragging = true
                lastDrag = v.translation
                drag = CGSize(width: v.translation.width - savedDrag.width, height: v.translation.height - savedDrag.height)
            }
            .onEnded { v in
                lastDrag = v.translation
                drag = CGSize(width: v.translation.width - savedDrag.width, height: v.translation.height - savedDrag.height)
                dragging = false
                finish()
                savedDrag = .zero
            }
    }

    private var pinchGesture: some Gesture {
        MagnificationGesture()
            .onChanged { scale in
                begin()
                pinching = true
                lastPinch = scale
                let rel = savedPinch > 0 ? scale / savedPinch : scale
                // Keep the live size inside the same limits the saved size uses.
                let target = (item.size * Float(rel)).clamped(0.02, 0.4)
                pinch = item.size > 0 ? CGFloat(target / item.size) : 1
            }
            .onEnded { _ in
                pinching = false
                if active { finish() }
                savedPinch = 1
            }
    }
}
