import Foundation

/// App-wide undo/redo stacks for file operations.
public final class OperationHistory: @unchecked Sendable {
    private let operations: FileOperations
    private let lock = NSLock()
    private var undoStack: [OperationBatch] = []
    private var redoStack: [OperationBatch] = []
    private let limit = 100

    public init(operations: FileOperations) {
        self.operations = operations
    }

    public var undoTitle: String? { locked { undoStack.last?.title } }
    public var redoTitle: String? { locked { redoStack.last?.title } }

    public func record(_ batch: OperationBatch) {
        guard !batch.changes.isEmpty else { return }
        locked {
            undoStack.append(batch)
            if undoStack.count > limit { undoStack.removeFirst() }
            redoStack.removeAll()
        }
    }

    public func undo() throws -> OperationBatch? {
        guard let batch = locked({ undoStack.popLast() }) else { return nil }
        let inverse = try reverse(batch)
        locked { redoStack.append(inverse) }
        return inverse
    }

    public func redo() throws -> OperationBatch? {
        guard let batch = locked({ redoStack.popLast() }) else { return nil }
        let inverse = try reverse(batch)
        locked { undoStack.append(inverse) }
        return inverse
    }

    /// If reversing stops half-way, what *was* reversed becomes its own undo step, so nothing is stranded.
    private func reverse(_ batch: OperationBatch) throws -> OperationBatch {
        do {
            return try operations.undo(batch)
        } catch let error as PartialOperationError {
            if !error.completed.changes.isEmpty { locked { undoStack.append(error.completed) } }
            throw error
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
