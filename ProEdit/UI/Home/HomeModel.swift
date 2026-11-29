import Foundation

@MainActor
final class HomeModel: ObservableObject {
    @Published private(set) var projects: [Project] = []
    @Published private(set) var creating = false
    @Published var error: String?

    private let store = ProjectStore.shared

    init() { refresh() }

    func refresh() {
        Task.detached(priority: .userInitiated) {
            let list = ProjectStore.shared.list()
            await MainActor.run { self.projects = list }
        }
    }

    /// Make a new project from picked items, in the order they were picked.
    func createProject(_ items: [PickedMedia], template: VideoTemplate?, onCreated: @escaping (String) -> Void) {
        guard !items.isEmpty else { return }
        creating = true
        error = nil
        Task {
            var clips: [Clip] = []
            for item in items {
                if let c = await MediaLibrary.shared.readClip(uri: item.uri, isImage: item.isImage) { clips.append(c) }
            }
            creating = false
            if clips.isEmpty {
                error = "Those videos could not be opened. Try other clips."
                return
            }
            let f = DateFormatter()
            f.setLocalizedDateFormatFromTemplate("MMMd")
            let blank = Project(name: "Video " + f.string(from: Date()), clips: clips)
            let project = template.map { blank.applyTemplate($0) } ?? blank
            store.saveNow(project)
            refresh()
            onCreated(project.id)
        }
    }

    func delete(_ id: String) {
        store.delete(id)
        refresh()
    }

    func clearThumbnailCache() -> Int64 { ThumbnailCache.clearDisk() }
}
