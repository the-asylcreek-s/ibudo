import IbudoCore
import IbudoDiffRuntime
import Testing

@Suite("Diff restore hint validation")
struct DiffRestoreHintValidatorSwiftPMTests {
  @Test("accepts canonical focused and selection anchors")
  func acceptsCanonicalAnchors() throws {
    let hints = DiffRestoreHints(
      focusedTarget: DiffFocusedTargetAnchor(fileID: "file-a", hunkID: "hunk-a", lineID: "line-a"),
      selection: DiffSelectionAnchor(
        start: DiffLineAnchor(fileID: "file-a", lineID: "line-a", side: .old, offset: 0),
        end: DiffLineAnchor(fileID: "file-b", lineID: "line-b", side: .new, offset: 3)
      )
    )

    #expect(DiffRestoreHintValidator.validated(hints, in: document()) == hints)
  }

  @Test("rejects reversed, stale, invalid-side, invalid-offset, and cross-file reversal")
  func rejectsInvalidTypedHints() {
    let invalidSelections = [
      selection(
        startFile: "file-a", startLine: "line-a", startSide: .old, startOffset: 2,
        endFile: "file-a", endLine: "line-a", endSide: .old, endOffset: 1),
      selection(
        startFile: "file-a", startLine: "stale", startSide: .old, startOffset: 0,
        endFile: "file-a", endLine: "line-a", endSide: .old, endOffset: 1),
      selection(
        startFile: "file-a", startLine: "line-a", startSide: .new, startOffset: 0,
        endFile: "file-b", endLine: "line-b", endSide: .new, endOffset: 1),
      selection(
        startFile: "file-a", startLine: "line-a", startSide: .old, startOffset: 99,
        endFile: "file-b", endLine: "line-b", endSide: .new, endOffset: 1),
      selection(
        startFile: "file-b", startLine: "line-b", startSide: .new, startOffset: 0,
        endFile: "file-a", endLine: "line-a", endSide: .old, endOffset: 1),
    ]

    for selection in invalidSelections {
      #expect(
        DiffRestoreHintValidator.validated(
          DiffRestoreHints(focusedTarget: nil, selection: selection),
          in: document()
        ) == nil
      )
    }
  }

  @Test("rejects persisted content and unrecognized values")
  func rejectsUnsafePersistedValues() {
    let valid = persistedValues()
    var contentBearing = valid
    contentBearing["content"] = "secret"
    var unrecognized = valid
    unrecognized["future_field"] = "value"

    #expect(
      DiffRestoreHintValidator.hints(
        from: ChangesPaneRendererRestoreState(values: contentBearing), in: document()) == nil)
    #expect(
      DiffRestoreHintValidator.hints(
        from: ChangesPaneRendererRestoreState(values: unrecognized), in: document()) == nil)
  }

  @Test("rejects a focused line outside its declared hunk")
  func rejectsFocusedLineHunkMismatch() {
    var values = persistedValues()
    values["focused_file"] = "file-a"
    values["focused_hunk"] = "hunk-a"
    values["focused_line"] = "stale"

    let hints = DiffRestoreHintValidator.hints(
      from: ChangesPaneRendererRestoreState(values: values), in: document())

    #expect(hints?.focusedTarget == nil)
    #expect(hints?.selection != nil)
  }

  private func selection(
    startFile: String,
    startLine: String,
    startSide: DiffLineSide,
    startOffset: Int,
    endFile: String,
    endLine: String,
    endSide: DiffLineSide,
    endOffset: Int
  ) -> DiffSelectionAnchor {
    DiffSelectionAnchor(
      start: DiffLineAnchor(
        fileID: startFile, lineID: startLine, side: startSide, offset: startOffset),
      end: DiffLineAnchor(fileID: endFile, lineID: endLine, side: endSide, offset: endOffset)
    )
  }

  private func persistedValues() -> [String: String] {
    [
      "selection_start_file": "file-a", "selection_start_line": "line-a",
      "selection_start_side": "old", "selection_start_offset": "0",
      "selection_end_file": "file-b", "selection_end_line": "line-b",
      "selection_end_side": "new", "selection_end_offset": "3",
    ]
  }

  private func document() -> DiffDocument {
    DiffDocument(
      documentID: "document", sourceKey: "test", generation: 1,
      files: [
        file(id: "file-a", hunkID: "hunk-a", lineID: "line-a", old: 1, new: nil),
        file(id: "file-b", hunkID: "hunk-b", lineID: "line-b", old: nil, new: 1),
      ],
      summary: DiffDocumentSummary(filesChanged: 2, additions: 1, deletions: 1),
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 262_144),
      capabilities: .disabled
    )
  }

  private func file(
    id: String,
    hunkID: String,
    lineID: String,
    old: Int?,
    new: Int?
  ) -> DiffFile {
    DiffFile(
      fileID: id, displayPath: id, oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: new == nil ? 0 : 1, deletions: old == nil ? 0 : 1),
      language: nil, isBinary: false, isGenerated: false, sizeClass: .renderable,
      sizeReasons: [],
      hunks: [
        DiffHunk(
          hunkID: hunkID, header: "header", oldRange: DiffRange(start: 1, count: 1),
          newRange: DiffRange(start: 1, count: 1),
          lines: [
            DiffLine(
              lineID: lineID, kind: old == nil ? .addition : .deletion,
              oldLineNumber: old, newLineNumber: new, content: "text")
          ]
        )
      ], fallback: nil
    )
  }
}
