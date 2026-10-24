import Foundation
import IbudoCore

/// Pending user choices only; completed regions never become presentation state.
struct GitSidebarConflictActionQueue {
  struct Entry {
    let id = UUID()
    var snapshot: GitConflictFileSnapshot
    var action: GitSidebarConflictAction
    var path: String { snapshot.path }
  }

  private(set) var entries: [Entry] = []
  var paths: Set<String> { Set(entries.map(\.path)) }

  func regionIDs(for path: String) -> Set<Int> {
    Set(entries.filter { $0.path == path }.compactMap {
      if case .accept(let regionID, _) = $0.action { return regionID }
      return nil
    })
  }

  func hasFileAction(for path: String) -> Bool {
    entries.contains {
      guard $0.path == path else { return false }
      if case .accept = $0.action { return false }
      return true
    }
  }

  mutating func enqueue(snapshot: GitConflictFileSnapshot, action: GitSidebarConflictAction) -> Bool {
    switch action {
    case .accept(let regionID, _):
      guard snapshot.document.regions.contains(where: { $0.id == regionID }),
        !regionIDs(for: snapshot.path).contains(regionID), !hasFileAction(for: snapshot.path) else { return false }
    case .undo, .stage:
      guard !paths.contains(snapshot.path) else { return false }
    }
    entries.append(Entry(snapshot: snapshot, action: action))
    return true
  }

  mutating func completeFirst(result: GitSidebarConflictPresentation?) throws {
    guard let completed = entries.first else { return }
    if case .accept(let regionID, let choice) = completed.action {
      let before = completed.snapshot
      guard let result, result.snapshot.repositoryID == before.repositoryID,
        result.snapshot.path == before.path,
        result.snapshot.document.data == (try before.document.replacing(regionID: regionID, with: choice)) else {
        throw GitConflictServiceError.outcomeUncertain
      }
      let remaining = before.document.regions.filter { $0.id != regionID }
      let updated = result.snapshot.document.regions
      guard remaining.count == updated.count else { throw GitConflictServiceError.outcomeUncertain }
      let regionIDs = Dictionary(uniqueKeysWithValues: zip(remaining, updated).map { ($0.id, $1.id) })
      for index in entries.indices.dropFirst() where entries[index].path == completed.path {
        guard entries[index].snapshot.capture == before.capture,
          case .accept(let oldID, let pendingChoice) = entries[index].action,
          let newID = regionIDs[oldID] else { throw GitConflictServiceError.staleSnapshot }
        entries[index].snapshot = result.snapshot
        entries[index].action = .accept(regionID: newID, choice: pendingChoice)
      }
    }
    entries.removeFirst()
  }

  mutating func remove(path: String) { entries.removeAll { $0.path == path } }
  mutating func removeAll() { entries.removeAll() }
}
