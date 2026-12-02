import Foundation
import IbudoCore

public enum GitCapturedDiffSource: Sendable, Equatable, Hashable {
  case commit(objectID: GitObjectID)
  case stash(objectID: GitObjectID)
  /// `direct` diffs the two committed snapshots without a merge base.
  case branch(GitBranchScopeRefs, direct: Bool)

  public var objectID: GitObjectID? {
    switch self {
    case .commit(let objectID), .stash(let objectID):
      objectID
    case .branch:
      nil
    }
  }
}

public enum GitCapturedDiffError: Error, Sendable, Equatable {
  case cancelled
  case timeout
  case gitUnavailable
  case objectUnavailable
  case outputBound
  case parseFailure
  case commandFailure
  case invalidFileRail
}

public struct GitCapturedDiffRequest: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let repoRoot: String
  public let requestID: GitRequestID
  public let documentID: String
  public let generation: Int
  public let source: GitCapturedDiffSource
  /// Limits the diff to this path. `oldPath` is a rename or copy source, so git still pairs it.
  public let path: RepositoryRelativePath?
  public let oldPath: RepositoryRelativePath?
  /// `--unified` lines; nil reads the default 3.
  public let contextLines: Int?

  var pathspecs: [String] { [oldPath, path].compactMap { $0?.rawValue } }

  public init(
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil,
    requestID: GitRequestID,
    documentID: String,
    generation: Int,
    source: GitCapturedDiffSource,
    path: RepositoryRelativePath? = nil,
    oldPath: RepositoryRelativePath? = nil,
    contextLines: Int? = nil
  ) {
    self.repositoryID = repositoryID ?? GitRepositoryID(root: repoRoot)
    self.repoRoot = self.repositoryID.root
    self.requestID = requestID
    self.documentID = documentID
    self.generation = generation
    self.source = source
    self.path = path
    self.oldPath = path == nil ? nil : oldPath
    self.contextLines = contextLines
  }
}

public struct GitCapturedDiffSnapshot: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let repoRoot: String
  public let requestID: GitRequestID
  public let source: GitCapturedDiffSource
  public let classification: GitUnifiedPatchClassification
  public let document: DiffDocument
  /// Set for branch sources.
  public let branch: GitBranchDiffResolution?

  public init(
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil,
    requestID: GitRequestID,
    source: GitCapturedDiffSource,
    classification: GitUnifiedPatchClassification,
    document: DiffDocument,
    branch: GitBranchDiffResolution? = nil
  ) {
    self.branch = branch
    self.repositoryID = repositoryID ?? GitRepositoryID(root: repoRoot)
    self.repoRoot = self.repositoryID.root
    self.requestID = requestID
    self.source = source
    self.classification = classification
    self.document = document
  }
}

extension GitCapturedDiffSnapshot {
  /// The read's file for `visible`'s path, carrying `visible`'s identity so context expansion and
  /// syntax highlighting accept it in place of the document's file.
  public func contextFile(for visible: DiffFile) throws -> DiffFile {
    guard let file = document.files.first(where: { $0.displayPath == visible.displayPath }) else {
      throw GitCapturedDiffError.objectUnavailable
    }
    let fileID = visible.fileID
    let hunks = file.hunks?.enumerated().map { index, hunk in
      let hunkID = "\(fileID):context:\(index)"
      return DiffHunk(
        hunkID: hunkID, header: hunk.header, oldRange: hunk.oldRange, newRange: hunk.newRange,
        lines: hunk.lines.enumerated().map { lineIndex, line in
          DiffLine(
            lineID: "\(hunkID):line:\(lineIndex)", kind: line.kind, oldLineNumber: line.oldLineNumber,
            newLineNumber: line.newLineNumber, content: line.content)
        })
    }
    return DiffFile(
      fileID: fileID, displayPath: file.displayPath, oldDisplayPath: file.oldDisplayPath,
      status: file.status, stats: file.stats, language: file.language, isBinary: file.isBinary,
      isGenerated: file.isGenerated, sizeClass: file.sizeClass, sizeReasons: file.sizeReasons,
      hunks: hunks, fallback: file.fallback, lane: file.lane)
  }
}
