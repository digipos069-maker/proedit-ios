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
    case pick(VideoTemplate?)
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

struct RootView: View {
    @EnvironmentObject private var router: AppRouter
    @StateObject private var home = HomeModel()

    var body: some View {
        NavigationStack(path: $router.path) {
            HomeView(model: home,
                     onNewVideo: { router.path.append(.pick($0)) },
                     onOpenProject: { router.path.append(.editor($0)) })
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .pick(let template):
                        // Pages slide in from the right and back out (the system push).
                        PickClipsView(nextLabel: "Next", onBack: { router.path.removeLast() }, onPicked: { items in
                            home.createProject(items, template: template) { id in
                                // Swap Choose clips for the editor, so Back goes to Home.
                                router.path = [.editor(id)]
                            }
                        })
                        .overlay { if home.creating { CreatingOverlay() } }
                        .toolbar(.hidden, for: .navigationBar)
                    case .editor(let id):
                        EditorView(projectId: id)
                            .toolbar(.hidden, for: .navigationBar)
                    case .export(let id):
                        ExportView(projectId: id)
                            .toolbar(.hidden, for: .navigationBar)
                    }
                }
        }
        .onChange(of: router.path) { path in
            if path.isEmpty { home.refresh() }
        }
    }
}

struct CreatingOverlay: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView().tint(Pro.coral).scaleEffect(1.4)
                Text("Getting your clips ready...").foregroundStyle(Pro.homeText)
            }
        }
        .transition(.opacity)
    }
}
