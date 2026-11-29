import AVFoundation
import SwiftUI
import UIKit

/// AVPlayerLayer in a view.
final class PlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerUIView {
        let v = PlayerUIView()
        v.backgroundColor = .black
        v.playerLayer.videoGravity = .resizeAspect
        v.playerLayer.player = player
        return v
    }

    func updateUIView(_ v: PlayerUIView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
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
    let onTextTap: (String) -> Void
    let onTextDoubleTap: (String) -> Void
    let onTextMove: (String, Float, Float, Float) -> Void
    let onTextMoveEnd: () -> Void

    var body: some View {
        GeometryReader { outer in
            let size = fit(aspect: aspect, in: outer.size)
            ZStack {
                PlayerLayerView(player: player)
                ForEach(texts) { t in
                    PositionedText(item: t, frame: size, selected: t.id == selectedTextId,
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
    let onTap: (String) -> Void
    let onDoubleTap: (String) -> Void
    let onMove: (String, Float, Float, Float) -> Void
    let onMoveEnd: () -> Void

    @State private var dragStart: (x: Float, y: Float)?
    @State private var pinchStart: Float?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if let img = TextRenderer.image(for: item, frame: frame, scale: displayScale) {
            Image(uiImage: img)
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 4).stroke(Pro.yellow, lineWidth: 1.5)
                            .padding(img.size.height * 0.12)
                    }
                }
                .contentShape(Rectangle())
                .gesture(drag.simultaneously(with: pinch))
                // Double tap opens the Text tool; one tap only selects.
                .onTapGesture(count: 2) { onDoubleTap(item.id) }
                .onTapGesture { onTap(item.id) }
                .position(x: CGFloat(item.x) * frame.width, y: CGFloat(item.y) * frame.height)
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { v in
                let start = dragStart ?? (item.x, item.y)
                if dragStart == nil { dragStart = start }
                let x = (start.x + Float(v.translation.width / frame.width)).clamped(0.02, 0.98)
                let y = (start.y + Float(v.translation.height / frame.height)).clamped(0.02, 0.98)
                onMove(item.id, x, y, item.size)
            }
            .onEnded { _ in
                dragStart = nil
                onMoveEnd()
            }
    }

    private var pinch: some Gesture {
        MagnificationGesture()
            .onChanged { scale in
                let start = pinchStart ?? item.size
                if pinchStart == nil { pinchStart = start }
                onMove(item.id, item.x, item.y, (start * Float(scale)).clamped(0.02, 0.4))
            }
            .onEnded { _ in
                pinchStart = nil
                onMoveEnd()
            }
    }
}
