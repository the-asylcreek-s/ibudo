public enum DiffRestoreHintValidator {
  private static let persistedKeys: Set<String> = [
    "focused_file", "focused_hunk", "focused_line",
    "selection_start_file", "selection_start_line", "selection_start_side",
    "selection_start_offset", "selection_end_file", "selection_end_line",
    "selection_end_side", "selection_end_offset",
  ]

  public static func hints(
    from state: ChangesPaneRendererRestoreState,
    in document: DiffDocument
  ) -> DiffRestoreHints? {
    guard Set(state.values.keys).isSubset(of: persistedKeys) else { return nil }
    let focusedTarget = focusedTarget(from: state.values)
    let selection = selection(from: state.values)
    return validated(
      DiffRestoreHints(focusedTarget: focusedTarget, selection: selection),
      in: document
    )
  }

  public static func validated(
    _ hints: DiffRestoreHints,
    in document: DiffDocument
  ) -> DiffRestoreHints? {
    let focusedTarget = hints.focusedTarget.flatMap { validated($0, in: document) }
    let selection = hints.selection.flatMap { validated($0, in: document) }
    guard focusedTarget != nil || selection != nil else { return nil }
    return DiffRestoreHints(focusedTarget: focusedTarget, selection: selection)
  }

  private static func focusedTarget(
    from values: [String: String]
  ) -> DiffFocusedTargetAnchor? {
    guard let fileID = values["focused_file"] else { return nil }
    return DiffFocusedTargetAnchor(
      fileID: fileID,
      hunkID: values["focused_hunk"],
      lineID: values["focused_line"]
    )
  }

  private static func selection(from values: [String: String]) -> DiffSelectionAnchor? {
    guard
      let start = lineAnchor(prefix: "selection_start", from: values),
      let end = lineAnchor(prefix: "selection_end", from: values)
    else { return nil }
    return DiffSelectionAnchor(start: start, end: end)
  }

  private static func lineAnchor(
    prefix: String,
    from values: [String: String]
  ) -> DiffLineAnchor? {
    guard
      let fileID = values["\(prefix)_file"],
      let lineID = values["\(prefix)_line"],
      let sideValue = values["\(prefix)_side"],
      let side = DiffLineSide(rawValue: sideValue),
      let offsetValue = values["\(prefix)_offset"],
      let offset = Int(offsetValue)
    else { return nil }
    return DiffLineAnchor(fileID: fileID, lineID: lineID, side: side, offset: offset)
  }

  private static func validated(
    _ target: DiffFocusedTargetAnchor,
    in document: DiffDocument
  ) -> DiffFocusedTargetAnchor? {
    guard let file = document.files.first(where: { $0.fileID == target.fileID }) else { return nil }
    let hunks = file.hunks ?? []
    if let hunkID = target.hunkID,
      !hunks.contains(where: { $0.hunkID == hunkID })
    {
      return nil
    }
    if let lineID = target.lineID {
      let candidateHunks = target.hunkID.map { id in hunks.filter { $0.hunkID == id } } ?? hunks
      guard candidateHunks.contains(where: { $0.lines.contains(where: { $0.lineID == lineID }) })
      else { return nil }
    }
    return target
  }

  private static func validated(
    _ selection: DiffSelectionAnchor,
    in document: DiffDocument
  ) -> DiffSelectionAnchor? {
    guard
      let start = position(of: selection.start, in: document),
      let end = position(of: selection.end, in: document),
      start <= end
    else { return nil }
    return selection
  }

  private static func position(
    of anchor: DiffLineAnchor,
    in document: DiffDocument
  ) -> RestorePosition? {
    guard anchor.offset >= 0 else { return nil }
    for (fileIndex, file) in document.files.enumerated() where file.fileID == anchor.fileID {
      for (hunkIndex, hunk) in (file.hunks ?? []).enumerated() {
        for (lineIndex, line) in hunk.lines.enumerated() where line.lineID == anchor.lineID {
          guard anchor.offset <= line.content.utf16.count else { return nil }
          switch anchor.side {
          case .old where line.oldLineNumber == nil: return nil
          case .new where line.newLineNumber == nil: return nil
          default:
            return RestorePosition(
              file: fileIndex,
              hunk: hunkIndex,
              line: lineIndex,
              side: anchor.side == .old ? 0 : 1,
              offset: anchor.offset
            )
          }
        }
      }
    }
    return nil
  }
}

private struct RestorePosition: Comparable {
  let file: Int
  let hunk: Int
  let line: Int
  let side: Int
  let offset: Int

  static func < (lhs: Self, rhs: Self) -> Bool {
    [lhs.file, lhs.hunk, lhs.line, lhs.side, lhs.offset]
      .lexicographicallyPrecedes([rhs.file, rhs.hunk, rhs.line, rhs.side, rhs.offset])
  }
}
