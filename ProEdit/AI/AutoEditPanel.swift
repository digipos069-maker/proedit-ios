import SwiftUI

/// Editor > Auto edit: pick a style or describe the video, and the user's own AI plans the edit.
/// The result is a normal timeline (one undo step), so everything can still be changed by hand.
struct AutoEditPanel: View {
    @ObservedObject var model: EditorModel
    @State private var preset: AutoEditPreset? = .highlight
    @State private var request = ""
    @State private var ready = AISettings.engineReady
    @State private var engineLine = AISettings.engineLine
    @State private var showSettings = false
    @FocusState private var typing: Bool

    /// What is sent: the typed words, or the preset, or both.
    private var fullRequest: String {
        let typed = request.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (preset, typed.isEmpty) {
        case (let p?, true): return p.request
        case (let p?, false): return p.request + " Also: " + typed
        case (nil, false): return typed
        case (nil, true): return AutoEditPreset.highlight.request
        }
    }

    var body: some View {
        PanelScaffold(title: "Auto edit", onDone: { typing = false; model.closePanel() }, maxBody: 340, header: {
            HeaderTab(label: "Auto edit", selected: true) {}
            if ready {
                Button { showSettings = true } label: {
                    Label(engineLine, systemImage: "sparkles")
                        .font(.system(size: 12))
                        .foregroundStyle(Pro.dim)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            }
        }) {
            if !ready {
                Text(AISettings.engine == .proedit
                     ? "ProEdit AI isn't switched on in this version yet. You can use your own Gemini, ChatGPT or Claude key instead."
                     : "Add your own AI key (Gemini, ChatGPT or Claude) and it will cut your clips into a finished video for you.")
                    .font(.system(size: 14)).foregroundStyle(.white)
                Button(AISettings.engine == .proedit ? "Use my own AI key" : "Add your AI key") { showSettings = true }
                    .buttonStyle(.pro(.primary, size: .medium, fill: true))
            } else if model.autoEditing {
                HStack(spacing: 10) {
                    ProgressView().tint(Pro.coral)
                    Text(model.autoEditStatus ?? "Working...").font(.system(size: 14)).foregroundStyle(.white)
                    Spacer()
                    Button("Cancel", action: model.cancelAutoEdit).buttonStyle(.pro(.secondary, size: .small))
                }
                .frame(minHeight: 44)
            } else {
                ChoiceRow {
                    ForEach(AutoEditPreset.allCases) { p in
                        Choice(label: p.label, selected: p == preset) {
                            preset = (preset == p) ? nil : p
                        }
                    }
                }
                TextField("Describe your video (optional), e.g. 30s happy reel for my mom", text: $request, axis: .vertical)
                    .font(.system(size: 15))
                    .lineLimit(1...3)
                    .focused($typing)
                    .padding(10)
                    .background(Pro.panelRaised, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(typing ? Pro.yellow : .clear, lineWidth: 1.5))
                if let summary = model.autoEditSummary {
                    Label(summary, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 13)).foregroundStyle(Pro.green)
                }
                Button {
                    typing = false
                    model.runAutoEdit(fullRequest)
                } label: {
                    Label(model.canRegenerate ? "Regenerate" : "Auto edit", systemImage: model.canRegenerate ? "arrow.clockwise" : "wand.and.stars")
                }
                .buttonStyle(.pro(.primary, size: .medium, fill: true))
                .disabled(model.project?.clips.isEmpty != false)
                Text(model.canRegenerate
                     ? "Regenerate starts again from your original clips. Undo goes back too."
                     : "Your phone checks every shot first, then the AI plans the edit. Add music first for cuts on the beat.")
                    .font(.system(size: 12)).foregroundStyle(Pro.dim)
                Button("Advanced: AI settings") { showSettings = true }
                    .font(.system(size: 12)).foregroundStyle(Pro.dim)
            }
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            ready = AISettings.engineReady
            engineLine = AISettings.engineLine
        }) {
            AISettingsView(onClose: { showSettings = false })
                .preferredColorScheme(.dark)
        }
    }
}
