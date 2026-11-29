import SwiftUI
import UIKit

/// ProEdit's own slider: a thin line with a small round handle. Used for every slider in the app.
/// - The yellow part shows the value. For ranges around zero (like -1...1) it grows from the middle.
/// - `onChange` runs while dragging (live preview), `onDone` when the finger lifts.
/// - Tap anywhere on the line to jump there.
struct SlideLine: View {
    let value: Float
    let range: ClosedRange<Float>
    let onChange: (Float) -> Void
    var onDone: () -> Void = {}

    @State private var dragging = false

    private let lineHeight: CGFloat = 3
    private let handle: CGFloat = 14
    private let touchHeight: CGFloat = 28

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width - handle)
            let span = max(0.0001, range.upperBound - range.lowerBound)
            let p = CGFloat((value.clamped(range.lowerBound, range.upperBound) - range.lowerBound) / span)
            let zero = range.lowerBound < 0 && range.upperBound > 0 ? CGFloat(-range.lowerBound / span) : 0
            let fillFrom = min(p, zero), fillTo = max(p, zero)

            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                    .frame(height: lineHeight)
                    .padding(.horizontal, handle / 2)
                Capsule().fill(Pro.yellow)
                    .frame(width: max(0, (fillTo - fillFrom) * w), height: lineHeight)
                    .offset(x: handle / 2 + fillFrom * w)
                if zero > 0 {
                    Rectangle().fill(Color.white.opacity(0.4)).frame(width: 1, height: 8)
                        .offset(x: handle / 2 + zero * w)
                }
                Circle().fill(Color.white)
                    .overlay(Circle().stroke(Pro.yellow, lineWidth: 2))
                    .frame(width: handle, height: handle)
                    .scaleEffect(dragging ? 1.25 : 1)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .offset(x: p * w)
            }
            .frame(height: touchHeight)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        if !dragging { withAnimation(.easeOut(duration: 0.12)) { dragging = true } }
                        let f = Float(((g.location.x - handle / 2) / w).clamped(0, 1))
                        onChange(range.lowerBound + f * span)
                    }
                    .onEnded { _ in
                        withAnimation(.easeOut(duration: 0.12)) { dragging = false }
                        onDone()
                    }
            )
        }
        .frame(height: touchHeight)
        .accessibilityElement()
        .accessibilityValue(Text(String(format: "%.2f", value)))
        .accessibilityAdjustableAction { dir in
            let step = (range.upperBound - range.lowerBound) / 20
            onChange((value + (dir == .increment ? step : -step)).clamped(range.lowerBound, range.upperBound))
            onDone()
        }
    }
}
