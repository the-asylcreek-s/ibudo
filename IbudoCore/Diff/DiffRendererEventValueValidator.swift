import Foundation

enum DiffRendererEventValueValidator {
  static func valid(_ selection: DiffSelectionChange) -> Bool {
    switch selection {
    case .set(let selection):
      return valid(selection)
    case .cleared:
      return true
    }
  }

  static func valid(_ focusedTarget: DiffFocusedTargetChange) -> Bool {
    switch focusedTarget {
    case .set(let focusedTarget):
      return valid(focusedTarget)
    case .cleared:
      return true
    }
  }

  static func valid(_ restoreHints: DiffRestoreHints) -> Bool {
    (restoreHints.focusedTarget.map(valid) ?? true)
      && (restoreHints.selection.map(valid) ?? true)
  }

  private static func valid(_ focusedTarget: DiffFocusedTargetAnchor) -> Bool {
    valid(focusedTarget.fileID)
      && (focusedTarget.hunkID.map(valid) ?? true)
      && (focusedTarget.lineID.map(valid) ?? true)
  }

  private static func valid(_ selection: DiffSelectionAnchor) -> Bool {
    valid(selection.start) && valid(selection.end)
  }

  private static func valid(_ anchor: DiffLineAnchor) -> Bool {
    valid(anchor.fileID) && valid(anchor.lineID) && anchor.offset >= 0
  }

  private static func valid(_ value: String) -> Bool {
    !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
}
