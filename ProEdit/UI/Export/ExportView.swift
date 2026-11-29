import SwiftUI
import UIKit

struct ExportView: View {
    let projectId: String
    @EnvironmentObject private var router: AppRouter
    @StateObject private var exporter = VideoExporter()
    @State private var project: Project?
    // Good defaults are already chosen: 1080p, 30 fps.
    @State private var shortSide = 1080
    @State private var fps = 30
    @State private var shareAfterSave = false
    @State private var shareURL: URL?

    private var phaseKind: Int {
        switch exporter.phase {
        case .idle: return 0
        case .running: return 1
        case .done: return 2
        case .failed: return 3
        }
    }

    private var settings: ExportSettings { ExportSettings(shortSide: shortSide, fps: fps) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button(action: leave) {
                    Image(systemName: "chevron.left").font(.system(size: 20, weight: .semibold)).frame(width: 48, height: 48)
                }
                .accessibilityLabel("Back to editor")
                Text("Save video").font(.system(size: 22, weight: .bold))
            }
            .frame(height: 60)

            ZStack(alignment: .top) {
                switch exporter.phase {
                case .running(let progress, let left, let step):
                    running(progress, left, step).transition(.opacity)
                case .done(let url):
                    done(url).transition(.opacity.combined(with: .scale(scale: 0.96)))
                case .idle, .failed:
                    options.transition(.opacity)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            // Each step fades into the next.
            .animation(.easeInOut(duration: 0.3), value: phaseKind)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Pro.black.ignoresSafeArea())
        .onAppear { project = ProjectStore.shared.load(projectId) }
        .onChange(of: exporter.phase) { phase in
            // Keep the screen on while saving, so the phone doesn't sleep mid-export.
            if case .running = phase { UIApplication.shared.isIdleTimerDisabled = true } else { UIApplication.shared.isIdleTimerDisabled = false }
        }
        .sheet(item: Binding(get: { shareURL.map(ShareItem.init) }, set: { shareURL = $0?.url })) { item in
            ShareSheet(items: [item.url])
        }
    }

    private func leave() {
        if case .running = exporter.phase { exporter.cancel() }
        exporter.reset()
        UIApplication.shared.isIdleTimerDisabled = false
        if !router.path.isEmpty { router.path.removeLast() }
    }

    // MARK: Options

    private var options: some View {
        VStack(alignment: .leading, spacing: 0) {
            if case .failed(let msg) = exporter.phase {
                Text(msg).foregroundStyle(Pro.coral).padding(.vertical, 12)
            }
            optionGroup("Quality", [(720, "720p"), (1080, "1080p"), (2160, "4K")], selected: $shortSide)
                .padding(.top, 16)
            optionGroup("Smoothness", [(24, "24 fps"), (30, "30 fps"), (60, "60 fps")], selected: $fps)
                .padding(.top, 24)
            if shortSide >= 2160 || fps >= 60 {
                Text("4K and 60 fps need a newer iPhone and take longer. 60 fps only helps if your clips were filmed at 60 fps.")
                    .font(.system(size: 13)).foregroundStyle(Pro.dim).padding(.top, 8)
            }
            Text("File size about \(settings.estimateSizeMb(durationMs: project?.durationMs ?? 0)) MB")
                .foregroundStyle(Pro.dim).padding(.top, 24)
            Spacer()
            Button {
                if let project { exporter.start(project, settings: settings) }
            } label: {
                Text("Save").font(.system(size: 20, weight: .bold)).frame(maxWidth: .infinity)
            }
            .buttonStyle(CoralButtonStyle(height: 60, radius: 18))
            .disabled(project == nil)
            Button {
                if let project { exporter.start(project, settings: settings) { url in shareURL = url } }
            } label: {
                Label("Share", systemImage: "square.and.arrow.up").font(.system(size: 18)).frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: 56))
            .disabled(project == nil)
            .padding(.top, 12)
            .padding(.bottom, 20)
        }
    }

    private func optionGroup(_ title: String, _ options: [(Int, String)], selected: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 17, weight: .semibold))
            HStack(spacing: 10) {
                ForEach(options, id: \.0) { option in
                    let value = option.0, label = option.1
                    let on = value == selected.wrappedValue
                    Button { selected.wrappedValue = value } label: {
                        Text(label).font(.system(size: 17, weight: on ? .bold : .regular)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 56)
                            .background(on ? Pro.yellow.opacity(0.15) : Pro.panel, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(on ? Pro.yellow : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: Progress and done

    private func running(_ progress: Double, _ left: Int?, _ step: String) -> some View {
        VStack(spacing: 8) {
            ZStack {
                Circle().stroke(Pro.panel, lineWidth: 12)
                Circle().trim(from: 0, to: progress).stroke(Pro.coral, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.2), value: progress)
                Text("\(Int(progress * 100))%").font(.system(size: 40, weight: .heavy))
            }
            .frame(width: 180, height: 180)
            .padding(.bottom, 16)
            Text("\(step)...").font(.system(size: 22, weight: .bold))
            Text(left.map(formatTimeLeft) ?? "working out the time left").foregroundStyle(Pro.dim)
            Button("Stop", action: exporter.cancel).buttonStyle(OutlineButtonStyle(height: 52)).padding(.top, 24)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 64)
    }

    private func done(_ url: URL) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 96)).foregroundStyle(Pro.green)
            Text("Saved to Photos").font(.system(size: 22, weight: .bold)).padding(.top, 8)
            Text("Find it in Photos > Recents").foregroundStyle(Pro.dim)
            Button { shareURL = url } label: {
                Label("Share", systemImage: "square.and.arrow.up").font(.system(size: 20, weight: .bold)).frame(maxWidth: .infinity)
            }
            .buttonStyle(CoralButtonStyle(height: 60, radius: 18))
            .padding(.top, 24)
            Button(action: leave) {
                Text("Back to editor").font(.system(size: 18)).frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: 56))
            .padding(.top, 4)
        }
        .padding(.top, 64)
    }
}

private struct ShareItem: Identifiable {
    let url: URL
    var id: URL { url }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
