import IbudoCore
import IbudoDiagnostics

enum GitHunkMutationDiagnostics {
  static func metadata(file: DiffFile, hunk: DiffHunk, anchorLine: DiffLine?,
    repositoryID: GitRepositoryID, surface: String) -> [String: ActivityMetadataValue] {
    var values: [String: ActivityMetadataValue] = [
      "diff.surface": .string(surface),
      "diff.mode": .string(file.lane == .staged ? "staged" : "unstaged"),
      "hunk.scope": .string(anchorLine == nil ? "git_hunk" : "change_block"),
      "git_hunk.old.start": .number(Double(hunk.oldRange.start)),
      "git_hunk.old.count": .number(Double(hunk.oldRange.count)),
      "git_hunk.new.start": .number(Double(hunk.newRange.start)),
      "git_hunk.new.count": .number(Double(hunk.newRange.count)),
    ]
    if repositoryID.endpoint == .local {
      values["file.path"] = .string(String(file.displayPath.prefix(160)))
    }
    if let anchorLine {
      values["hunk.anchor.kind"] = .string(anchorLine.kind.rawValue)
      if let number = anchorLine.oldLineNumber ?? anchorLine.newLineNumber {
        values["hunk.anchor.number"] = .number(Double(number))
      }
    }
    if let selection = DiffHunkSelection(hunk: hunk, anchorLine: anchorLine) {
      values["hunk.old.start"] = .number(Double(selection.oldRange.start))
      values["hunk.old.count"] = .number(Double(selection.oldRange.count))
      values["hunk.new.start"] = .number(Double(selection.newRange.start))
      values["hunk.new.count"] = .number(Double(selection.newRange.count))
      values["hunk.additions"] = .number(Double(selection.additions))
      values["hunk.deletions"] = .number(Double(selection.deletions))
    }
    return values
  }

  static func traceAttributes(_ metadata: [String: ActivityMetadataValue]) -> [String: RuntimeTraceAttributeValue] {
    metadata.mapValues {
      switch $0 {
      case .string(let value): .string(value)
      case .number(let value): .number(value)
      case .bool(let value): .bool(value)
      case .null: .null
      }
    }
  }
}
