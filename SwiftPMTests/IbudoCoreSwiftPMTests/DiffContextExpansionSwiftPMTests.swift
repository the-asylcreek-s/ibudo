import IbudoCore
import Testing

struct DiffContextExpansionSwiftPMTests {
  @Test func crossGapSelectionIncludesHiddenTextAndRemapsChangingLineIDs() throws {
    let sparse = file(context: 3)
    let complete = file(context: 60)
    let expansion = DiffContextExpansion(file: sparse)
    let anchor = DiffSelectionAnchor(
      start: DiffLineAnchor(fileID: "f", lineID: "3:context:43", side: .new, offset: 0),
      end: DiffLineAnchor(fileID: "f", lineID: "3:context:97", side: .new, offset: "line 97".utf16.count))
    func document(_ file: DiffFile) -> DiffDocument {
      DiffDocument(documentID: "d", sourceKey: "source", generation: 1, files: [file],
        summary: DiffDocumentSummary(filesChanged: 1, additions: 2, deletions: 2),
        renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0), capabilities: DiffRendererCapabilities(commentChip: true))
    }
    #expect(ComposerDiffSelection.resolve(anchor, in: document(sparse), repoRoot: "/repo") == nil)
    let remapped = try expansion.remapSelection(anchor, to: complete)
    let selection = try #require(ComposerDiffSelection.resolve(remapped, in: document(complete), repoRoot: "/repo"))
    #expect(selection.selectedText == (43...97).map { "line \($0)" }.joined(separator: "\n"))
    #expect(selection.lineRange.startLine == 43 && selection.lineRange.endLine == 97)
    #expect(throws: DiffContextExpansion.Failure.self) {
      try expansion.remapSelection(anchor, to: file(context: 60, replacement: "new edit"))
    }
  }

  @Test func revealsOnlyRequestedEdgeAndMergesWhenGapCloses() throws {
    var state = DiffContextExpansion(file: file(context: 3))
    #expect(state.gaps.map(\.count) == [36, 53, nil])
    let leading = state.gaps[0]
    try state.reveal(leading, direction: .above, from: file(context: 23), contextLines: 23)
    #expect(state.file.hunks?.first?.newRange.start == 17)
    #expect(state.file.hunks?.last?.newRange.start == 97)
    #expect(state.file.stats == DiffStats(additions: 2, deletions: 2))

    try state.reveal(state.gaps[1], direction: .below, from: file(context: 43), contextLines: 43)
    #expect(state.gaps[1].count == 33)
    #expect(state.file.hunks?.last?.newRange.start == 97)
    try state.reveal(state.gaps[1], direction: .above, from: file(context: 63), contextLines: 63)
    #expect(state.gaps[1].count == 13)
    try state.reveal(state.gaps[1], direction: .all, from: file(context: 76), contextLines: 76)
    #expect(state.file.hunks?.count == 1)
    let numbers = state.file.hunks!.flatMap(\.lines).compactMap(\.newLineNumber)
    #expect(numbers == Array(17...103))
  }

  @Test func tailExpansionStopsAtEndAndDoesNotRevealLeadingContext() throws {
    var state = DiffContextExpansion(file: file(context: 3))
    try state.reveal(state.gaps.last!, direction: .below, from: file(context: 23), contextLines: 23)
    #expect(state.file.hunks!.last!.lines.last!.newLineNumber == 123)
    #expect(state.gaps.first!.count == 36)
    try state.reveal(state.gaps.last!, direction: .below, from: file(context: 43), contextLines: 43)
    #expect(state.file.hunks!.last!.lines.last!.newLineNumber == 140)
    #expect(state.gaps.allSatisfy { $0.afterHunk != nil })
  }

  @Test func unrelatedEditAndMissingContextCannotReplaceVisibleDiff() throws {
    var state = DiffContextExpansion(file: file(context: 3))
    let original = state.file
    #expect(throws: DiffContextExpansion.Failure.self) {
      try state.reveal(state.gaps[0], direction: .above,
        from: file(context: 23, replacement: "edited"), contextLines: 23)
    }
    #expect(state.file == original)
    let limited = DiffFile(fileID: original.fileID, displayPath: original.displayPath,
      oldDisplayPath: nil, status: .modified, stats: original.stats, language: nil,
      isBinary: false, isGenerated: false, sizeClass: .renderable, sizeReasons: [],
      hunks: nil, fallback: .metadataOnly(reason: "sidebar_preview_limit"), lane: .unstaged)
    #expect(throws: DiffContextExpansion.Failure.self) {
      try state.reveal(state.gaps[0], direction: .above, from: limited, contextLines: 23)
    }
    #expect(state.file == original)
  }

  @Test func endOfFileWithoutNewlineCanBeRevealed() throws {
    var state = DiffContextExpansion(file: file(context: 3, noNewline: true))
    try state.reveal(state.gaps.last!, direction: .below,
      from: file(context: 23, noNewline: true), contextLines: 23)
    try state.reveal(state.gaps.last!, direction: .below,
      from: file(context: 43, noNewline: true), contextLines: 43)
    #expect(state.file.hunks!.last!.lines.last!.kind == .noNewline)
    #expect(state.gaps.allSatisfy { $0.afterHunk != nil })
  }

  @Test func completeAddedAndDeletedFilesHaveNoExpansionControls() {
    for kind in [DiffLineKind.addition, .deletion] {
      let old = DiffRange(start: kind == .deletion ? 1 : 0, count: kind == .deletion ? 1 : 0)
      let new = DiffRange(start: kind == .addition ? 1 : 0, count: kind == .addition ? 1 : 0)
      let hunk = DiffHunk(hunkID: "h", header: "header", oldRange: old, newRange: new,
        lines: [DiffLine(lineID: "l", kind: kind, oldLineNumber: kind == .deletion ? 1 : nil,
          newLineNumber: kind == .addition ? 1 : nil, content: "whole file")])
      let file = DiffFile(fileID: "f", displayPath: "f", oldDisplayPath: nil,
        status: kind == .addition ? .added : .deleted, stats: DiffStats(additions: 1, deletions: 0),
        language: nil, isBinary: false, isGenerated: false, sizeClass: .renderable,
        sizeReasons: [], hunks: [hunk], fallback: nil, lane: .unstaged)
      #expect(DiffContextExpansion(file: file).gaps.isEmpty)
    }
  }

  private func file(context: Int, replacement: String = "changed", noNewline: Bool = false) -> DiffFile {
    var windows: [ClosedRange<Int>] = []
    for change in [40, 100] {
      let window = max(1, change - context)...min(140, change + context)
      if let previous = windows.last, previous.upperBound + 1 >= window.lowerBound {
        windows[windows.count - 1] = previous.lowerBound...window.upperBound
      } else { windows.append(window) }
    }
    let hunks = windows.map { window in
      var lines = window.flatMap { number -> [DiffLine] in
        if number == 40 || number == 100 {
          return [
            DiffLine(lineID: "\(context):old:\(number)", kind: .deletion,
              oldLineNumber: number, newLineNumber: nil, content: "line \(number)"),
            DiffLine(lineID: "\(context):new:\(number)", kind: .addition,
              oldLineNumber: nil, newLineNumber: number, content: "\(replacement) \(number)")
          ]
        }
        return [DiffLine(lineID: "\(context):context:\(number)", kind: .context,
          oldLineNumber: number, newLineNumber: number, content: "line \(number)")]
      }
      if noNewline && window.upperBound == 140 {
        lines.append(DiffLine(lineID: "newline", kind: .noNewline,
          oldLineNumber: nil, newLineNumber: nil, content: "\\ No newline at end of file"))
      }
      let range = DiffRange(start: window.lowerBound, count: window.count)
      return DiffHunk(hunkID: "\(context):\(window.lowerBound)", header: "@@ header @@",
        oldRange: range, newRange: range, lines: lines)
    }
    return DiffFile(fileID: "f", displayPath: "file.txt", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 2, deletions: 2), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: hunks, fallback: nil, lane: .unstaged)
  }
}
