import CryptoKit
import Foundation

public struct ComposerDiffSelection: Equatable, Sendable {
  public let location: ComposerSourceLocation
  public let lineRange: ComposerSourceLineRange
  public let side: DiffLineSide
  public let selectedText: String
  public let selectedTextDigest: String

  public var displayLabel: String {
    "\(ComposerSourceComment.displayPath(for: location)):\(side.rawValue):\(lineRange.label)"
  }

  public static func resolve(
    _ range: DiffSelectionAnchor,
    in document: DiffDocument,
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil, remoteTarget: TerminalContextTarget? = nil
  ) -> ComposerDiffSelection? {
    guard document.capabilities.commentChip else { return nil }
    return resolveAnchor(range, in: document, repoRoot: repoRoot, repositoryID: repositoryID, remoteTarget: remoteTarget)
  }

  static func resolveAnchor(
    _ range: DiffSelectionAnchor, in document: DiffDocument, repoRoot: String,
    repositoryID: GitRepositoryID? = nil, remoteTarget: TerminalContextTarget? = nil
  ) -> ComposerDiffSelection? {
    guard range.start.fileID == range.end.fileID,
      range.start.side == range.end.side,
      let file = document.files.first(where: { $0.fileID == range.start.fileID }),
      !file.isBinary, file.fallback == nil, file.loadState == nil,
      file.sizeClass == .renderable,
      !(range.start.side == .old && file.status == .added),
      !(range.start.side == .new && file.status == .deleted),
      let hunks = file.hunks
    else { return nil }
    let side = range.start.side
    let lines = hunks.flatMap(\.lines).compactMap { line -> (number: Int, line: DiffLine)? in
      guard line.kind != .noNewline,
        let number = side == .old ? line.oldLineNumber : line.newLineNumber
      else { return nil }
      return (number, line)
    }
    guard let start = lines.firstIndex(where: { $0.line.lineID == range.start.lineID }),
      let end = lines.firstIndex(where: { $0.line.lineID == range.end.lineID }),
      start <= end,
      range.start.offset == 0,
      range.end.offset == lines[end].line.content.utf16.count,
      let lineRange = try? ComposerSourceLineRange(
        startLine: lines[start].number, endLine: lines[end].number)
    else { return nil }
    let selected = lines[start...end]
    guard selected.enumerated().allSatisfy({ $0.element.number == lineRange.startLine + $0.offset })
    else { return nil }
    let path = side == .old ? file.oldDisplayPath ?? file.displayPath : file.displayPath
    guard let relativePath = RepositoryRelativePath(rawValue: path),
      let location = location(path: relativePath.rawValue, repoRoot: repoRoot, repositoryID: repositoryID, remoteTarget: remoteTarget)
    else { return nil }
    var text = ""
    var digest = SHA256()
    for (index, item) in selected.enumerated() {
      let piece = (index > 0 ? "\n" : "") + item.line.content
      digest.update(data: Data(piece.utf8))
      if text.utf8.count <= ComposerSourceComment.selectedTextUTF8ByteLimit {
        let budget = ComposerSourceComment.selectedTextUTF8ByteLimit + 4 - text.utf8.count
        text += String(decoding: piece.utf8.prefix(max(0, budget)), as: UTF8.self)
      }
    }
    return ComposerDiffSelection(
      location: location, lineRange: lineRange, side: side, selectedText: text,
      selectedTextDigest: digest.finalize().map { String(format: "%02x", $0) }.joined())
  }

  static func location(
    path: String, repoRoot: String, repositoryID: GitRepositoryID?,
    remoteTarget: TerminalContextTarget?
  ) -> ComposerSourceLocation? {
    guard repositoryID == nil || repositoryID?.root == repoRoot,
      let path = RepositoryRelativePath(rawValue: path)?.rawValue else { return nil }
    switch repositoryID?.endpoint ?? .local {
    case .local:
      guard remoteTarget == nil, let local = try? LocalFileLocation(path: path, rootPath: repoRoot)
      else { return nil }
      return .ownerFile(local)
    case .ssh(let launch):
      guard let target = remoteTarget, target.locality == .remote,
        target.remoteConnectionGeneration != nil, target.remoteCapabilitySessionID != nil,
        let remote = try? RemoteFileLocation(sourcePaneContentID: target.paneContentID,
          launchIdentity: launch, rootPath: repoRoot,
          path: (repoRoot == "/" ? "/" : repoRoot + "/") + path)
      else { return nil }
      return .remote(remote)
    }
  }
}
