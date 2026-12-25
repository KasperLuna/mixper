import Foundation

/// Session-scoped undo/redo stacks. Recording a new state always clears redo;
/// the view model keeps selection and mode out of the stored states.
struct PlaylistHistory<State> {
    private var undoStack: [State] = []
    private var redoStack: [State] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    mutating func record(_ previous: State) {
        undoStack.append(previous)
        redoStack.removeAll()
    }

    mutating func undo(current: State) -> State? {
        guard let previous = undoStack.popLast() else { return nil }
        redoStack.append(current)
        return previous
    }

    mutating func redo(current: State) -> State? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        return next
    }
}
