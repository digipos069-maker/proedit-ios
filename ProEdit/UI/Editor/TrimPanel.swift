import SwiftUI
import UIKit

private enum Grab { case start, end, middle }

/// Trim and split for one clip. The whole source is shown; the parts that will be cut are dark.
/// Drag the yellow edges to cut. Drag or tap in the middle to look at a frame.
struct TrimPanel: View {
    let draft: TrimDraft
    @ObservedObject var model: EditorModel

    @State private var grab: Grab = .middle
    @State private var startAt: (start: Int64, end: Int64, peek: Int64)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Trim clip").font(.system(size: 22, weight: .bold))
                Spacer()
                Button(action: model.finishTrim) {
                    Text("Done").font(.system(size: 16, weight: .bold)).foregroundStyle(.black)
                        .padding(.horizontal, 20).frame(height: 44)
                        .background(Pro.green, in: Capsule())
                }
            }
            HStack {
                label("Start", formatPrecise(draft.startMs), .leading)
                Spacer()
                label("Clip length", formatPrecise(draft.endMs - draft.startMs), .center)
                Spacer()
                label("End", formatPrecise(draft.endMs), .trailing)
            }
            GeometryReader { geo in
                strip(width: geo.size.width)
            }
            .frame(height: 72)
            Text("Drag the yellow edges to cut the start or end").font(.system(size: 14)).foregroundStyle(Pro.dim)
            HStack {
                Spacer()
                ToolButton(icon: "scissors", label: "Split here", action: model.splitInTrim)
                Spacer()
                ToolButton(icon: "plus.square.on.square", label: "Copy", action: model.duplicateInTrim)
                Spacer()
                ToolButton(icon: "trash", label: "Delete", action: model.deleteInTrim)
                Spacer()
            }
        }
        .padding(16)
        .background(Pro.panel, in: UnevenRoundedCorners(radius: 20))
    }

    private func label(_ title: String, _ value: String, _ align: HorizontalAlignment) -> some View {
        VStack(alignment: align, spacing: 2) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Pro.dim)
            Text(value).font(.system(size: 16, weight: .semibold))
        }
    }

    private func strip(width w: CGFloat) -> some View {
        let total = max(1, CGFloat(draft.sourceDurationMs))
        let msPerPt = total / max(1, w)
        let xs = CGFloat(draft.startMs) / msPerPt
        let xe = CGFloat(draft.endMs) / msPerPt
        let px = CGFloat(draft.previewMs) / msPerPt
        let h: CGFloat = 72
        let tileW = h * 16 / 9
        let tiles = Int(ceil(w / tileW))
        _ = model.thumbVersion // redraw when frames arrive

        return ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                ForEach(0..<max(1, tiles), id: \.self) { i in
                    let ms = Int64((CGFloat(i) * tileW + tileW / 2) * msPerPt)
                    ZStack {
                        Pro.panelRaised
                        if let img = model.thumbnails.get(draft.uri, ms: (ms / 500) * 500) {
                            Image(uiImage: img).resizable().scaledToFill()
                        }
                    }
                    .frame(width: tileW, height: h)
                    .clipped()
                }
            }
            .frame(width: w, height: h, alignment: .leading)
            .clipped()
            Rectangle().fill(Color.black.opacity(0.65)).frame(width: max(0, xs), height: h)
            Rectangle().fill(Color.black.opacity(0.65)).frame(width: max(0, w - xe), height: h).offset(x: xe)
            RoundedRectangle(cornerRadius: 6).stroke(Pro.yellow, lineWidth: 3)
                .frame(width: max(0, xe - xs), height: h).offset(x: xs)
            RoundedRectangle(cornerRadius: 4).fill(Pro.yellow).frame(width: 14, height: h).offset(x: xs - 7)
            RoundedRectangle(cornerRadius: 4).fill(Pro.yellow).frame(width: 14, height: h).offset(x: xe - 7)
            Rectangle().fill(Color.white).frame(width: 2, height: h).offset(x: px - 1)
        }
        .frame(width: w, height: h)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if startAt == nil {
                        let x = v.startLocation.x
                        let reach: CGFloat = 32
                        if abs(x - xs) <= reach && abs(x - xs) <= abs(x - xe) { grab = .start }
                        else if abs(x - xe) <= reach { grab = .end }
                        else { grab = .middle }
                        startAt = (draft.startMs, draft.endMs, Int64(x * msPerPt))
                    }
                    guard let s = startAt else { return }
                    let delta = Int64(v.translation.width * msPerPt)
                    switch grab {
                    case .start: model.updateTrim(startMs: s.start + delta, endMs: s.end, seekMs: s.start + delta)
                    case .end: model.updateTrim(startMs: s.start, endMs: s.end + delta, seekMs: s.end + delta)
                    case .middle: model.previewInTrim(s.peek + delta, dragging: true)
                    }
                }
                .onEnded { v in
                    let moved = abs(v.translation.width) > 3
                    if grab == .middle && !moved { model.previewInTrim(Int64(v.location.x * msPerPt), dragging: false) }
                    else { model.trimDragEnd() }
                    startAt = nil
                }
        )
    }
}

/// Icon plus a short word. Big enough to hit with a thumb.
struct ToolButton: View {
    let icon: String
    let label: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 22))
                Text(label).font(.system(size: 12)).lineLimit(1)
            }
            .foregroundStyle(.white)
            .frame(minWidth: 66, minHeight: 62)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }
}
