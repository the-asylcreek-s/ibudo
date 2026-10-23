import AppKit
import IbudoCore
import SwiftUI

struct GitDiffNativeInteraction {
  let hints: DiffRestoreHints
  let revision: Int
  let selectionChanged: (DiffFile, DiffSelectionAnchor?) -> Void
  let editorWindowChanged: (NSWindow?) -> Void
  var authorityID: String?

  func selection(in file: DiffFile, hunks: [DiffHunk]) -> DiffSelectionAnchor? {
    guard let hunk = hunks.first else { return nil }
    return NativeChangesSelection.clipped(hints.selection, to: hunk, in: file)
  }

  func shouldScroll(hunks: [DiffHunk]) -> Bool {
    let line = hints.selection?.start.lineID ?? hints.focusedTarget?.lineID
    return hunks.contains { $0.lines.contains { $0.lineID == line } }
  }
}

struct GitDiffEditorWindowReader: NSViewRepresentable {
  let changed: (NSWindow?) -> Void

  func makeNSView(context: Context) -> GitDiffEditorWindowView {
    let view = GitDiffEditorWindowView()
    view.changed = changed
    return view
  }
  func updateNSView(_ view: GitDiffEditorWindowView, context: Context) { view.changed = changed }
  static func dismantleNSView(_ view: GitDiffEditorWindowView, coordinator: ()) { view.changed(nil) }
}

final class GitDiffEditorWindowView: NSView {
  var changed: (NSWindow?) -> Void = { _ in }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    changed(window)
  }
}
