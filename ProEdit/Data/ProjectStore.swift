import Foundation

/// Saves each project as one small JSON file in the app's Documents/projects folder.
final class ProjectStore: @unchecked Sendable {
    static let shared = ProjectStore()

    private let dir: URL
    private let queue = DispatchQueue(label: "ProjectStore")
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private let decoder = JSONDecoder()

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        dir = docs.appendingPathComponent("projects", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func fileFor(_ id: String) -> URL { dir.appendingPathComponent("\(id).json") }

    /// Save in the background. The newest call wins.
    func save(_ project: Project) {
        queue.async { self.saveNow(project) }
    }

    /// Blocking save (used when leaving the editor). The file is tiny, so this is fast.
    func saveNow(_ project: Project) {
        guard let data = try? encoder.encode(project) else { return }
        // .atomic writes to a temp file and renames it, so a crash never leaves half a project.
        try? data.write(to: fileFor(project.id), options: .atomic)
    }

    /// Wait until queued saves are written.
    func flush() { queue.sync {} }

    func load(_ id: String) -> Project? {
        flush()
        guard let data = try? Data(contentsOf: fileFor(id)) else { return nil }
        return try? decoder.decode(Project.self, from: data)
    }

    func list() -> [Project] {
        flush()
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { url in (try? Data(contentsOf: url)).flatMap { try? decoder.decode(Project.self, from: $0) } }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func delete(_ id: String) {
        queue.sync { try? FileManager.default.removeItem(at: fileFor(id)) }
    }
}
