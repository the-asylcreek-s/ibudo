import Foundation

/// Stores only undo data; resolved regions are never retained as presentation state.
public struct GitConflictUndoHistory: Sendable {
  private var previous: [Data] = []
  private var expected: GitConflictFileCapture?

  public init() {}
  public var isEmpty: Bool { previous.isEmpty }

  @discardableResult
  public mutating func reconcile(_ capture: GitConflictFileCapture) -> Bool {
    guard let expected, expected != capture else { return false }
    self = Self()
    return true
  }

  public mutating func record(before: GitConflictFileCapture, after: GitConflictFileCapture) {
    reconcile(before)
    previous.append(before.data)
    expected = after
  }

  public func dataToRestore(for capture: GitConflictFileCapture) throws -> Data {
    guard expected == capture, let data = previous.last else {
      throw GitConflictServiceError.staleSnapshot
    }
    return data
  }

  public mutating func didRestore(_ capture: GitConflictFileCapture) {
    _ = previous.popLast()
    expected = previous.isEmpty ? nil : capture
  }
}
