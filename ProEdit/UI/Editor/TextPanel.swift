import CoreText
import SwiftUI
import UIKit

private let textColors: [UInt32] = [0xFFFF_FFFF, 0xFFFF_C93C, 0xFFFF_4F5A, 0xFF4A_A3FF, 0xFF2F_C58A, 0xFF9B_7BFF, 0xFF00_0000]

/// Edit a title or a sticker: words, look, color, size, how long it shows.
struct TextPanel: View {
    let item: TextItem
    @ObservedObject var model: EditorModel
    @FocusState private var typing: Bool
    /// What is typed is kept here first. Writing every key straight back into the field breaks
    /// letters that are still being put together (Khmer vowels and subscripts), so the field
    /// owns the text and the project follows it.
    @State private var draft = ""

    var body: some View {
        PanelScaffold(title: item.isSticker ? "Sticker" : "Text", onDone: { typing = false; model.closePanel() }) {
            if !item.isSticker {
                TextField("Your text", text: $draft, axis: .vertical)
                    .font(Font(ProFont.font(size: 16, bold: false, for: draft) as CTFont))
                    .lineSpacing(ProFont.hasKhmer(draft) ? 4 : 0)
                    .lineLimit(1...3)
                    .focused($typing)
                    .padding(10)
                    .background(Pro.panelRaised, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(typing ? Pro.yellow : .clear, lineWidth: 1.5))
                    .onChange(of: typing) { on in if !on { model.commitLive() } }
                    .onChange(of: draft) { v in if v != item.text { model.updateTextLive { $0.text = v } } }
                    .onChange(of: item.text) { v in if !typing && v != draft { draft = v } } // undo, redo
                    .onChange(of: item.id) { _ in draft = item.text }
                    .onAppear { draft = item.text }
                ChoiceRow {
                    ForEach(TextStyleId.allCases) { st in
                        Choice(label: st.label, selected: st == item.style) {
                            model.updateTextLive { $0.style = st }
                            model.commitLive()
                        }
                    }
                }
                ChoiceRow {
                    ForEach(TextAnimation.allCases) { a in
                        Choice(label: a == .none ? "No animation" : a.label, selected: a == item.animation) {
                            model.updateTextLive { $0.animation = a }
                            model.commitLive()
                        }
                    }
                }
                HStack(spacing: 10) {
                    ForEach(textColors, id: \.self) { c in
                        Button {
                            model.updateTextLive { $0.colorArgb = c }
                            model.commitLive()
                        } label: {
                            Circle().fill(Color(uiColor: UIColor(argb: c)))
                                .frame(width: 34, height: 34)
                                .overlay(Circle().stroke(item.colorArgb == c ? Pro.yellow : Pro.panelRaised, lineWidth: 3))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            LabeledSlider(label: "Size", valueText: "\(Int((item.size * 1000).rounded()))", value: item.size, range: 0.02...0.3,
                          onChange: { v in model.updateTextLive { $0.size = v } }, onDone: model.commitLive)
            LabeledSlider(label: "Shows for", valueText: formatPrecise(item.durationMs), value: Float(item.durationMs) / 1000, range: 0.5...15,
                          onChange: { v in model.updateTextLive { $0.durationMs = Int64(v * 1000) } }, onDone: model.commitLive)
            HStack(spacing: 8) {
                Button("Start here", action: model.textStartHere).buttonStyle(.pro(.secondary, size: .small))
                Button("Copy", action: model.duplicateText).buttonStyle(.pro(.secondary, size: .small))
                Button("Delete", action: model.deleteText).buttonStyle(.pro(.danger, size: .small))
            }
            Hint("Drag it on the video to move it. Pinch to make it bigger or smaller.")
        }
    }
}

/// Music or voiceover: volume, fades, which part of the song, where it starts.
struct AudioPanel: View {
    let track: AudioTrack
    @ObservedObject var model: EditorModel

    var body: some View {
        PanelScaffold(title: track.name, onDone: model.closePanel) {
            LabeledSlider(label: "Volume", valueText: "\(Int((track.volume * 100).rounded()))%", value: track.volume, range: 0...2,
                          onChange: { v in model.updateAudioLive { $0.volume = v } }, onDone: model.commitLive)
            LabeledSlider(label: "Fade in", valueText: formatPrecise(track.fadeInMs), value: Float(track.fadeInMs) / 1000, range: 0...5,
                          onChange: { v in model.updateAudioLive { $0.fadeInMs = Int64(v * 1000) } }, onDone: model.commitLive)
            LabeledSlider(label: "Fade out", valueText: formatPrecise(track.fadeOutMs), value: Float(track.fadeOutMs) / 1000, range: 0...5,
                          onChange: { v in model.updateAudioLive { $0.fadeOutMs = Int64(v * 1000) } }, onDone: model.commitLive)
            if track.kind == .music && track.sourceDurationMs > 2_000 {
                LabeledSlider(label: "Song starts from", valueText: formatPrecise(track.startMs), value: Float(track.startMs) / 1000,
                              range: 0...Float(track.sourceDurationMs - 1_000) / 1000,
                              onChange: { v in model.setAudioSourceStartLive(Int64(v * 1000)) }, onDone: model.commitLive)
            }
            HStack(spacing: 8) {
                Button("Start here", action: model.audioStartHere).buttonStyle(.pro(.secondary, size: .small))
                Button("Delete", action: model.deleteAudio).buttonStyle(.pro(.danger, size: .small))
            }
            Hint("Blue rows are sound. Plays from \(formatPrecise(track.offsetMs)) for \(formatPrecise(track.durationMs)).")
        }
    }
}
