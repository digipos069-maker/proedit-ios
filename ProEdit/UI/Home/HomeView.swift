import AVFoundation
import SwiftUI
import UIKit

private enum HomeTab: String, CaseIterable {
    case home = "Home", templates = "Templates", me = "Me"
    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .templates: return "square.grid.2x2.fill"
        case .me: return "person.fill"
        }
    }
}

/// How many videos "My videos" shows before "See all" is tapped.
private let previewCount = 6

extension VideoTemplate {
    var gradient: [Color] {
        switch self {
        case .travel: return [Color(hex: 0xFF9A5A), Color(hex: 0xFF5F6D), Color(hex: 0x3B2A5A), Color(hex: 0x1C2244)]
        case .birthday: return [Color(hex: 0xF6B4C8), Color(hex: 0xE86F9A), Color(hex: 0x5C2A52)]
        case .vlog: return [Color(hex: 0x2F6B3A), Color(hex: 0x5FAE5A), Color(hex: 0x1E3D24)]
        }
    }
}

struct HomeView: View {
    @ObservedObject var model: HomeModel
    let onNewVideo: (VideoTemplate?) -> Void
    let onOpenProject: (String) -> Void

    @State private var tab: HomeTab = .home
    @State private var toDelete: Project?

    var body: some View {
        ZStack {
            Pro.black.ignoresSafeArea()
            VStack(spacing: 0) {
                ZStack {
                    switch tab {
                    case .home: homeTab.transition(.opacity)
                    case .templates: templatesTab.transition(.opacity)
                    case .me: MeTab(model: model).transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(.easeInOut(duration: 0.22), value: tab)
                bottomTabs
            }
            if model.creating { CreatingOverlay() }
        }
        .alert(item: $toDelete) { p in
            Alert(title: Text("Delete \"\(p.name)\"?"),
                  message: Text("The project is removed from ProEdit. Your original videos stay in Photos."),
                  primaryButton: .destructive(Text("Delete")) { model.delete(p.id) },
                  secondaryButton: .cancel(Text("Keep")))
        }
        .onAppear { model.refresh() }
    }

    // MARK: Home tab

    @State private var showAll = false

    private var homeTab: some View {
        let shown = showAll ? model.projects : Array(model.projects.prefix(previewCount))
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("ProEdit").font(.system(size: 19, weight: .bold)).foregroundStyle(Pro.homeText)
                    Spacer()
                    Button { withAnimation(.easeInOut(duration: 0.22)) { tab = .me } } label: {
                        Image(systemName: "person.fill").foregroundStyle(Pro.homeText)
                            .frame(width: 40, height: 40).background(Pro.card, in: Circle())
                    }
                    .accessibilityLabel("Profile")
                }
                .padding(.bottom, 6)

                Button { onNewVideo(nil) } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "plus").font(.system(size: 28, weight: .bold))
                        Text("New video").font(.system(size: 18, weight: .bold))
                        Text("Pick clips from your gallery").font(.system(size: 13)).opacity(0.9)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 84)
                    .background(Pro.coral, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)

                if let err = model.error {
                    Text(err).foregroundStyle(Pro.coral).padding(.top, 10)
                        .onTapGesture { model.error = nil }
                }

                Text("Start from a template").font(.system(size: 16, weight: .bold)).foregroundStyle(Pro.homeText)
                    .padding(.top, 14).padding(.bottom, 10)
                HStack(spacing: 10) {
                    ForEach(VideoTemplate.allCases) { t in
                        TemplateCard(template: t, height: 80) { onNewVideo(t) }
                    }
                }

                HStack {
                    Text("My videos").font(.system(size: 16, weight: .bold)).foregroundStyle(Pro.homeText)
                    Spacer()
                    if model.projects.count > previewCount {
                        Button(showAll ? "Show less" : "See all") { showAll.toggle() }
                            .font(.system(size: 13)).foregroundStyle(Pro.dim)
                    }
                }
                .padding(.top, 14).padding(.bottom, 10)

                if model.projects.isEmpty {
                    Text("Your videos will show here. Tap New video to start.")
                        .font(.system(size: 14)).foregroundStyle(Pro.dim).padding(.vertical, 8)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 14) {
                    ForEach(shown) { p in
                        ProjectCard(project: p)
                            .onTapGesture { onOpenProject(p.id) }
                            .contextMenu {
                                Button(role: .destructive) { toDelete = p } label: { Label("Delete project", systemImage: "trash") }
                            }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
    }

    // MARK: Templates tab

    private var templatesTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Templates").font(.system(size: 19, weight: .bold)).foregroundStyle(Pro.homeText)
                Text("Pick a template, then choose your clips.").font(.system(size: 13)).foregroundStyle(Pro.dim)
                    .padding(.bottom, 4)
                ForEach(VideoTemplate.allCases) { t in
                    TemplateCard(template: t, height: 150, subtitle: t.summary) { onNewVideo(t) }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
    }

    // MARK: Bottom tabs

    private var bottomTabs: some View {
        HStack {
            ForEach(HomeTab.allCases, id: \.self) { t in
                Button { withAnimation(.easeInOut(duration: 0.22)) { tab = t } } label: {
                    VStack(spacing: 2) {
                        Image(systemName: t.icon).font(.system(size: 20))
                        Text(t.rawValue).font(.system(size: 12))
                    }
                    .foregroundStyle(t == tab ? Color.white : Pro.tabOff)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 4)
        .background(Pro.black)
        .overlay(alignment: .top) { Rectangle().fill(Pro.border).frame(height: 1) }
    }
}

struct TemplateCard: View {
    let template: VideoTemplate
    let height: CGFloat
    var subtitle: String?
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: template.gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(alignment: .leading, spacing: 2) {
                    Text(template.label).font(.system(size: subtitle == nil ? 14 : 20, weight: .bold))
                    if let subtitle { Text(subtitle).font(.system(size: 13)).opacity(0.9) }
                }
                .foregroundStyle(.white)
                .padding(10)
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct ProjectCard: View {
    let project: Project
    @State private var thumb: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ZStack(alignment: .bottomTrailing) {
                Rectangle().fill(Pro.card)
                if let thumb {
                    Image(uiImage: thumb).resizable().scaledToFill()
                }
                Text(formatDuration(project.durationMs))
                    .font(.system(size: 11)).foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                    .padding(6)
            }
            .frame(height: 104)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.bottom, 4)
            Text(project.name).font(.system(size: 13, weight: .bold)).foregroundStyle(Pro.homeText).lineLimit(1)
            Text(formatEdited(project.updatedAt)).font(.system(size: 12)).foregroundStyle(Pro.dim).lineLimit(1)
        }
        .contentShape(Rectangle())
        .task(id: project.clips.first?.uri) { await loadThumb() }
    }

    private func loadThumb() async {
        guard let c = project.clips.first else { return }
        if c.isImage {
            if let cg = await MediaLibrary.shared.image(for: c.uri, maxSide: 360) { thumb = UIImage(cgImage: cg) }
            return
        }
        guard let asset = await MediaLibrary.shared.asset(for: c.uri) else { return }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 360, height: 360)
        if let cg = try? await gen.image(at: cmTime(c.startMs)).image { thumb = UIImage(cgImage: cg) }
    }
}

private struct MeTab: View {
    @ObservedObject var model: HomeModel
    @State private var message: String?
    @State private var showAI = false
    @State private var aiRefresh = 0

    private var aiLine: String {
        _ = aiRefresh
        let p = AISettings.provider
        if AISettings.engine == .proedit { return ProEditCloud.isConfigured ? "Auto edit with ProEdit AI" : "ProEdit AI is not set up yet" }
        return AISettings.isReady ? "Own key: \(p.shortLabel) · \(AISettings.model(for: p))" : "Add your Gemini, ChatGPT or Claude key"
    }

    private var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Me").font(.system(size: 19, weight: .bold)).foregroundStyle(Pro.homeText)
            HStack(spacing: 14) {
                Image(systemName: "person.fill").font(.system(size: 28)).foregroundStyle(Pro.homeText)
                    .frame(width: 56, height: 56).background(Pro.card, in: Circle())
                VStack(alignment: .leading) {
                    Text("ProEdit").font(.system(size: 16, weight: .bold)).foregroundStyle(Pro.homeText)
                    Text("Version \(version)").font(.system(size: 13)).foregroundStyle(Pro.dim)
                }
            }
            .padding(.top, 16)
            Button { showAI = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles").font(.system(size: 18)).foregroundStyle(Pro.yellow)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AI Assistant").font(.system(size: 15, weight: .semibold)).foregroundStyle(Pro.homeText)
                        Text(aiLine).font(.system(size: 12)).foregroundStyle(Pro.dim).lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(Pro.dim)
                }
                .padding(12)
                .background(Pro.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.top, 18)
            Button("Clear thumbnail cache") {
                let bytes = model.clearThumbnailCache()
                message = "Thumbnail cache cleared (\(bytes / 1024) KB)."
            }
            .buttonStyle(.pro(.secondary, size: .medium))
            .padding(.top, 18)
            Text(message ?? "Thumbnails are made again when you open a video.")
                .font(.system(size: 13)).foregroundStyle(Pro.dim).padding(.top, 8)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .sheet(isPresented: $showAI, onDismiss: { aiRefresh += 1 }) {
            AISettingsView(onClose: { showAI = false })
                .preferredColorScheme(.dark)
        }
    }
}
