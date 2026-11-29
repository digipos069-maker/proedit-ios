import AVFoundation
import SwiftUI
import UIKit

@main
struct ProEditApp: App {
    @StateObject private var router = AppRouter()

    init() {
        // Play sound even when the silent switch is on (it is a video editor).
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(router)
                .preferredColorScheme(.dark)
                .tint(Pro.coral)
        }
    }
}

enum Route: Hashable {
    case editor(String)
    case export(String)
}

@MainActor
final class AppRouter: ObservableObject {
    @Published var path: [Route] = []
}

/// What the Choose clips screen hands back.
struct PickedMedia: Hashable {
    let uri: String
    let isImage: Bool
}

/// "New video" was tapped (maybe from a template).
struct PickRequest: Identifiable {
    let id = UUID()
    let template: VideoTemplate?
}

struct RootView: View {
    @EnvironmentObject private var router: AppRouter
    @StateObject private var home = HomeModel()
    @State private var picking: PickRequest?

    var body: some View {
        NavigationStack(path: $router.path) {
            HomeView(model: home,
                     onNewVideo: { picking = PickRequest(template: $0) },
                     onOpenProject: { router.path.append(.editor($0)) })
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .editor(let id):
                        EditorView(projectId: id)
                            .toolbar(.hidden, for: .navigationBar)
                    case .export(let id):
                        ExportView(projectId: id)
                            .toolbar(.hidden, for: .navigationBar)
                    }
                }
        }
        .fullScreenCover(item: $picking) { req in
            PickClipsView(nextLabel: "Next", onBack: { picking = nil }, onPicked: { items in
                picking = nil
                home.createProject(items, template: req.template) { id in router.path.append(.editor(id)) }
            })
        }
        .onChange(of: router.path) { path in
            if path.isEmpty { home.refresh() }
        }
    }
}
