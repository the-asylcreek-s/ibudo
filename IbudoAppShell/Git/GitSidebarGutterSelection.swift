import AppKit
import IbudoCore

/// AppKit sends the whole drag to its initial text view, including points over sibling hunks.
@MainActor
final class GitSidebarGutterSelection {
  private let views = NSHashTable<GitSidebarDiffTextView>.weakObjects()
  private var file: DiffFile?
  private var context: ChangesPaneContext?
  private var start: DiffLine?
  private(set) var isDragging = false

  func register(_ view: GitSidebarDiffTextView, file: DiffFile, context: ChangesPaneContext?) {
    if self.file != file || self.context != context {
      clear()
      self.file = file
      self.context = context
    }
    views.add(view)
  }

  func begin(in view: GitSidebarDiffTextView, at point: NSPoint) {
    clear()
    start = view.gutterLine(at: point)
    isDragging = start != nil
    drag(to: view.convert(point, to: nil))
  }

  func drag(to point: NSPoint) {
    guard isDragging, let start, let (_, _, end) = target(at: point) else { return }
    guard let selection = selection(from: start, to: end) else {
      for view in views.allObjects { view.groupSelection = nil }
      return
    }
    for view in views.allObjects { view.groupSelection = selection.lineIDs }
  }

  func finish(at point: NSPoint) {
    guard isDragging, let start, let (view, local, end) = target(at: point),
      let selection = selection(from: start, to: end) else { clear(); return }
    drag(to: point)
    isDragging = false
    self.start = nil
    view.emitGroupSelection(selection.anchor, at: local)
  }

  func clear() {
    start = nil
    isDragging = false
    for view in views.allObjects { view.groupSelection = nil }
  }

  private func target(at point: NSPoint) -> (GitSidebarDiffTextView, NSPoint, DiffLine)? {
    for view in views.allObjects where view.window != nil {
      let local = view.convert(point, from: nil)
      guard view.visibleRect.contains(local), let line = view.gutterLine(at: local) else { continue }
      return (view, local, line)
    }
    return nil
  }

  private func selection(from first: DiffLine, to last: DiffLine) -> (anchor: DiffSelectionAnchor, lineIDs: Set<String>)? {
    guard let file else { return nil }
    let lines = file.hunks?.flatMap(\.lines) ?? []
    guard let firstIndex = lines.firstIndex(where: { $0.lineID == first.lineID }),
      let lastIndex = lines.firstIndex(where: { $0.lineID == last.lineID }) else { return nil }
    let selected = Array(lines[min(firstIndex, lastIndex)...max(firstIndex, lastIndex)])
    guard let anchor = Self.commentAnchor(fileID: file.fileID, lines: selected) else { return nil }
    return (anchor, Set(selected.filter { $0.kind != .noNewline }.map(\.lineID)))
  }

  static func commentAnchor(fileID: String, lines: [DiffLine], side preferredSide: DiffLineSide? = nil) -> DiffSelectionAnchor? {
    // A unified drag can cross both sides; the composer still refers to one file version.
    let side = preferredSide ?? (lines.contains { $0.kind == .addition } ? .new
      : lines.contains { $0.kind == .deletion } ? .old : .new)
    let numbered = lines.filter { $0.kind != .noNewline && (side == .old ? $0.oldLineNumber : $0.newLineNumber) != nil }
    guard let start = numbered.first, let end = numbered.last else { return nil }
    return DiffSelectionAnchor(
      start: DiffLineAnchor(fileID: fileID, lineID: start.lineID, side: side, offset: 0),
      end: DiffLineAnchor(fileID: fileID, lineID: end.lineID, side: side, offset: end.content.utf16.count))
  }
}
