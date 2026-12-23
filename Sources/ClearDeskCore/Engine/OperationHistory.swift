import Foundation

/// App-wide undo/redo stacks for file operations.
public final class OperationHistory: @unchecked Sendable {
    private struct Step {
        let batch: OperationBatch
        /// What was left when reversing stopped half-way.
        var isLeftover = false
    }

    private let operations: FileOperations
    private let lock = NSLock()
    private var undoStack: [Step] = []
    private var redoStack: [Step] = []
    private let limit = 100

    public init(operations: FileOperations) {
        self.operations = operations
    }

    public var undoTitle: String? { locked { undoStack.last?.batch.title } }
    public var redoTitle: String? { locked { redoStack.last?.batch.title } }

    public func record(_ batch: OperationBatch) {
        guard !batch.changes.isEmpty else { return }
        locked {
            undoStack.append(Step(batch: batch))
            if undoStack.count > limit { undoStack.removeFirst() }
            redoStack.removeAll()
        }
    }

    public func undo() throws -> OperationBatch? { try reverse(from: \.undoStack, to: \.redoStack) }
    public func redo() throws -> OperationBatch? { try reverse(from: \.redoStack, to: \.undoStack) }

    /// If reversing stops half-way, the part that worked moves to the other stack and the rest stays here to try again.
    /// A leftover that makes no progress when retried is dropped, so it can't block older steps for good.
    private func reverse(
        from source: ReferenceWritableKeyPath<OperationHistory, [Step]>,
        to destination: ReferenceWritableKeyPath<OperationHistory, [Step]>
    ) throws -> OperationBatch? {
        guard let step = locked({ self[keyPath: source].popLast() }) else { return nil }
        do {
            let inverse = try operations.undo(step.batch)
            locked { self[keyPath: destination].append(Step(batch: inverse)) }
            return inverse
        } catch let error as PartialOperationError {
            let progressed = !error.completed.changes.isEmpty
            locked {
                if progressed { self[keyPath: destination].append(Step(batch: error.completed)) }
                if progressed || !step.isLeftover {
                    let rest = OperationBatch(title: step.batch.title, changes: error.remaining)
                    self[keyPath: source].append(Step(batch: rest, isLeftover: true))
                }
            }
            throw error
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
