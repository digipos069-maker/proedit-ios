import Foundation

/// Undo and redo by keeping earlier versions of the (small, value-type) project.
struct EditHistory {
    private var undoStack: [Project] = []
    private var redoStack: [Project] = []
    private let limit: Int
    private(set) var current: Project

    init(_ initial: Project, limit: Int = 200) {
        current = initial
        self.limit = limit
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    mutating func push(_ next: Project) {
        if next == current { return }
        undoStack.append(current)
        if undoStack.count > limit { undoStack.removeFirst() }
        redoStack.removeAll()
        current = next
    }

    mutating func undo() -> Project? {
        guard let previous = undoStack.popLast() else { return nil }
        redoStack.append(current)
        current = previous
        return current
    }

    mutating func redo() -> Project? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        current = next
        return current
    }
}
