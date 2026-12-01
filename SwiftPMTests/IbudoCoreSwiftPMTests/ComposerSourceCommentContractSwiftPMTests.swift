import IbudoCore
import Testing

@Suite("ComposerSourceCommentContractSwiftPMTests")
struct ComposerSourceCommentContractSwiftPMTests {
  @Test
  func lineRangesRequirePositiveAscendingLines() throws {
    #expect(throws: ComposerSourceLineRangeValidationError.invalidStartLine) {
      try ComposerSourceLineRange(startLine: 0, endLine: 1)
    }
    #expect(throws: ComposerSourceLineRangeValidationError.invalidEndLine) {
      try ComposerSourceLineRange(startLine: 1, endLine: -1)
    }
    #expect(throws: ComposerSourceLineRangeValidationError.descendingRange) {
      try ComposerSourceLineRange(startLine: 4, endLine: 3)
    }

    let singleLine = try ComposerSourceLineRange(startLine: 7, endLine: 7)
    let multipleLines = try ComposerSourceLineRange(startLine: 7, endLine: 11)

    #expect(singleLine.label == "L7")
    #expect(multipleLines.label == "L7-L11")
  }

  @Test
  func commentsTrimOnlyOuterWhitespaceAndRejectEmptyText() throws {
    let location = try LocalFileLocation(path: "/workspace/Sources/App.swift")
    let range = try ComposerSourceLineRange(startLine: 10, endLine: 14)

    #expect(throws: ComposerSourceCommentValidationError.emptyCommentText) {
      try ComposerSourceComment(
        id: ComposerSourceCommentID("empty"),
        location: location,
        lineRange: range,
        selectedText: "value",
        commentText: " \n\t "
      )
    }

    let comment = try ComposerSourceComment(
      id: ComposerSourceCommentID("trimmed"),
      location: location,
      lineRange: range,
      selectedText: "value",
      commentText: " \n first line\n\n second line \t"
    )

    #expect(comment.commentText == "first line\n\n second line")
  }

  @Test
  func commentLocationMustBeValidatedBeforeCreation() {
    #expect(throws: LocalFileLocationValidationError.remotePath) {
      try LocalFileLocation(path: "ssh://prod/srv/App.swift")
    }
  }

  @Test
  func ownerFilesKeepValidatedPathsAndRelativeLabels() throws {
    let file = try LocalFileLocation(path: "Sources/App.swift", rootPath: "/owner")
    let source = ComposerSourceLocation(capturing: .local(file))
    let comment = try ComposerSourceComment(
      id: .init("owner"), location: source, lineRange: .init(startLine: 3, endLine: 4),
      selectedText: "lines", commentText: "Review")
    #expect(comment.location == .ownerFile(file))
    #expect(comment.displayLabel == "Sources/App.swift:L3-L4")
    #expect(comment.serializedLabel == "/owner/Sources/App.swift:L3-L4")
    #expect(throws: LocalFileLocationValidationError.self) {
      try LocalFileLocation(path: "../elsewhere.swift", rootPath: "/owner")
    }
  }

  @Test
  func selectedTextCaptureUsesUTF8ByteLimit() throws {
    let ascii = try makeComment(id: "ascii", selectedText: String(repeating: "a", count: 65_537))
    let exactMultibyte = try makeComment(
      id: "exact-multibyte",
      selectedText: String(repeating: "🙂", count: 16_384)
    )
    let truncatedMultibyte = try makeComment(
      id: "truncated-multibyte",
      selectedText: String(repeating: "a", count: 65_535) + "🙂"
    )

    #expect(ascii.selectedText.utf8.count == 65_536)
    #expect(ascii.selectedTextWasTruncated)
    #expect(exactMultibyte.selectedText.utf8.count == 65_536)
    #expect(!exactMultibyte.selectedTextWasTruncated)
    #expect(truncatedMultibyte.selectedText.utf8.count == 65_535)
    #expect(truncatedMultibyte.selectedText == String(repeating: "a", count: 65_535))
    #expect(truncatedMultibyte.selectedTextWasTruncated)
  }

  @Test
  func commentTextUpdatePreservesBoundedSourceProvenance() throws {
    let original = try makeComment(
      id: "update",
      location: LocalFileLocation(
        path: "Sources/App.swift",
        rootPath: "/workspace"
      ),
      range: ComposerSourceLineRange(startLine: 4, endLine: 8),
      selectedText: String(repeating: "a", count: 65_535) + "🙂",
      commentText: "original"
    )

    let updated = try original.updatingCommentText(" \n revised\n\n text \t")

    #expect(updated.id == original.id)
    #expect(updated.location == original.location)
    #expect(updated.lineRange == original.lineRange)
    #expect(updated.selectedText == original.selectedText)
    #expect(updated.selectedTextWasTruncated)
    #expect(updated.commentText == "revised\n\n text")

    #expect(throws: ComposerSourceCommentValidationError.emptyCommentText) {
      try original.updatingCommentText(" \n\t ")
    }
    #expect(original.commentText == "original")
    #expect(original.selectedTextWasTruncated)
  }

  @Test
  func displayLabelsUseContainedRootRelativePaths() throws {
    let relative = try makeComment(
      id: "relative",
      location: LocalFileLocation(
        path: "Sources/App.swift",
        rootPath: "/workspace/./project"
      ),
      range: ComposerSourceLineRange(startLine: 10, endLine: 14)
    )
    let absolute = try makeComment(
      id: "absolute",
      location: LocalFileLocation(path: "/workspace/Sources/App.swift"),
      range: ComposerSourceLineRange(startLine: 3, endLine: 3)
    )

    #expect(relative.displayPath == "Sources/App.swift")
    #expect(relative.displayLabel == "Sources/App.swift:L10-L14")
    #expect(absolute.displayPath == "/workspace/Sources/App.swift")
    #expect(absolute.displayLabel == "/workspace/Sources/App.swift:L3")
  }

  @Test
  func serializationPreservesOrderingDuplicatesAndOverlaps() throws {
    let first = try makeComment(
      id: "first",
      range: ComposerSourceLineRange(startLine: 10, endLine: 14),
      commentText: "first"
    )
    let duplicate = try makeComment(
      id: "duplicate",
      range: ComposerSourceLineRange(startLine: 10, endLine: 14),
      commentText: "duplicate"
    )
    let overlap = try makeComment(
      id: "overlap",
      range: ComposerSourceLineRange(startLine: 12, endLine: 16),
      commentText: "overlap"
    )

    let draft = ComposerDraft(sourceComments: [first, duplicate, overlap])

    #expect(
      draft.renderableText == """
        Comments:
        - /workspace/Sources/App.swift:L10-L14
          first
        - /workspace/Sources/App.swift:L10-L14
          duplicate
        - /workspace/Sources/App.swift:L12-L16
          overlap
        """
    )
  }

  @Test
  func serializationUsesExactSectionsSeparatorsAndIndentation() throws {
    let comment = try makeComment(
      id: "multiline",
      range: ComposerSourceLineRange(startLine: 10, endLine: 14),
      commentText: "first line\n\nsecond line"
    )

    #expect(ComposerDraft().renderableText == "")
    #expect(
      ComposerDraft(sourceComments: [comment]).renderableText
        == "Comments:\n- /workspace/Sources/App.swift:L10-L14\n  first line\n  \n  second line"
    )
    #expect(
      ComposerDraft(bodyText: "Refactor this branch.", sourceComments: [comment]).renderableText
        == "Refactor this branch.\n\nComments:\n- /workspace/Sources/App.swift:L10-L14\n  first line\n  \n  second line"
    )
    #expect(
      ComposerDraft(bodyText: " \n\t ", sourceComments: [comment]).renderableText
        == "Comments:\n- /workspace/Sources/App.swift:L10-L14\n  first line\n  \n  second line"
    )
    #expect(ComposerDraft(bodyText: "body only\n").renderableText == "body only\n")
  }

  @Test
  func serializationEscapesOriginalPathCharactersOnce() throws {
    let location = try LocalFileLocation(path: "/workspace/a\\b\rc\nd.swift")
    let comment = try makeComment(id: "escaped", location: location)

    #expect(
      ComposerDraft(sourceComments: [comment]).renderableText
        == "Comments:\n- /workspace/a\\\\b\\rc\\nd.swift:L10\n  comment"
    )
  }

  @Test
  func serializationIndentsLinesAfterFoundationUnicodeSeparators() throws {
    let comment = try makeComment(
      id: "unicode-separators",
      commentText: "first\u{0085}second\u{2028}third\u{2029}fourth"
    )

    #expect(
      ComposerDraft(sourceComments: [comment]).renderableText
        == "Comments:\n- /workspace/Sources/App.swift:L10\n  first\u{0085}  second\u{2028}  third\u{2029}  fourth"
    )
  }

  @Test
  func serializationOmitsSensitiveProvenance() throws {
    let comment = try makeComment(
      id: "secret-id",
      location: LocalFileLocation(
        path: "Sources/App.swift",
        rootPath: "/secret/root"
      ),
      selectedText: "secret selected source",
      commentText: "safe comment"
    )

    let output = ComposerDraft(sourceComments: [comment]).renderableText

    #expect(output == "Comments:\n- /secret/root/Sources/App.swift:L10\n  safe comment")
    #expect(!output.contains("secret-id"))
    #expect(!output.contains("secret selected source"))
    #expect(!output.contains("selectedTextWasTruncated"))
    #expect(!output.contains("rootPath"))
  }

  private func makeComment(
    id: String,
    location: LocalFileLocation? = nil,
    range: ComposerSourceLineRange? = nil,
    selectedText: String = "let value = 1",
    commentText: String = "comment"
  ) throws -> ComposerSourceComment {
    try ComposerSourceComment(
      id: ComposerSourceCommentID(id),
      location: location ?? LocalFileLocation(path: "/workspace/Sources/App.swift"),
      lineRange: range ?? ComposerSourceLineRange(startLine: 10, endLine: 10),
      selectedText: selectedText,
      commentText: commentText
    )
  }
}
