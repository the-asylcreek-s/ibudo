import Foundation

public enum DiffNavigationTarget: String, Sendable, Codable, Equatable, CaseIterable {
  case previousFile
  case nextFile
  case previousHunk
  case nextHunk
}

public struct DiffNavigationIntent: Sendable, Codable, Equatable {
  public let target: DiffNavigationTarget
  public init(target: DiffNavigationTarget) { self.target = target }
}

public struct DiffCopyIntent: Sendable, Codable, Equatable {
  public let range: DiffSelectionAnchor?
  public init(range: DiffSelectionAnchor?) { self.range = range }
}

public struct DiffHunkIntent: Sendable, Codable, Equatable {
  public let fileID: String
  public let hunkID: String

  public init(fileID: String, hunkID: String) {
    self.fileID = fileID
    self.hunkID = hunkID
  }
}

public struct DiffFileSelectionIntent: Sendable, Codable, Equatable {
  public let path: RepositoryRelativePath
  public let origin: DiffFileRailSelectionOrigin
  public let revision: Int

  public init(
    path: RepositoryRelativePath,
    origin: DiffFileRailSelectionOrigin,
    revision: Int = 0
  ) {
    self.path = path
    self.origin = origin
    self.revision = revision
  }
}

public struct DiffFileActionIntent: Sendable, Codable, Equatable {
  public let actionID: DiffOpaqueActionID

  public init(actionID: DiffOpaqueActionID) {
    self.actionID = actionID
  }
}

public struct DiffFileDiffRequestIntent: Sendable, Codable, Equatable {
  public let path: RepositoryRelativePath

  public init(path: RepositoryRelativePath) {
    self.path = path
  }
}

public struct DiffCommentChipIntent: Sendable, Codable, Equatable {
  public let mutationID: String
  public let commentID: String
  public let range: DiffSelectionAnchor
  public let commentText: String

  public init(
    mutationID: String, commentID: String, range: DiffSelectionAnchor, commentText: String
  ) {
    self.mutationID = mutationID
    self.commentID = commentID
    self.range = range
    self.commentText = commentText
  }
}

public struct ChangesPaneSourceModeIntent: Sendable, Codable, Equatable {
  public let mode: ChangesPaneDiffMode
  public let revision: Int

  public init(mode: ChangesPaneDiffMode, revision: Int = 0) {
    self.mode = mode
    self.revision = revision
  }
}

public struct ChangesPaneFileRailVisibilityIntent: Sendable, Codable, Equatable {
  public let isVisible: Bool
  public let revision: Int

  public init(isVisible: Bool, revision: Int = 0) {
    self.isVisible = isVisible
    self.revision = revision
  }
}

public enum DiffRendererIntent: Sendable, Codable, Equatable {
  case navigate(DiffNavigationIntent)
  case copy(DiffCopyIntent)
  case selectFile(DiffFileSelectionIntent)
  case changeFileRailFilter(DiffFileRailFilterState)
  case invokeFileAction(DiffFileActionIntent)
  case requestFileDiff(DiffFileDiffRequestIntent)
  case discardHunk(DiffHunkIntent)
  case requestCommentChip(DiffCommentChipIntent)
  case updateCommentChip(DiffCommentUpdateIntent)
  case removeCommentChip(DiffCommentRemoveIntent)
  case setCommentEditorFocus(Bool)
  case refreshChangesPane
  case selectChangesPaneSourceMode(ChangesPaneSourceModeIntent)
  case setChangesPaneFileRailVisibility(ChangesPaneFileRailVisibilityIntent)
  case retryChangesPane

  fileprivate enum Kind: String, Codable {
    case navigate
    case copy
    case selectFile
    case changeFileRailFilter
    case invokeFileAction
    case requestFileDiff
    case discardHunk
    case requestCommentChip
    case updateCommentChip
    case removeCommentChip
    case setCommentEditorFocus
    case refreshChangesPane
    case selectChangesPaneSourceMode
    case setChangesPaneFileRailVisibility
    case retryChangesPane
  }

  private enum CodingKeys: String, CodingKey {
    case type
    case mutationID
    case commentID
    case commentText
    case isFocused
    case target
    case range
    case fileID
    case hunkID
    case lineID
    case side
    case path
    case origin
    case filterText
    case actionID
    case mode
    case isVisible
    case revision
  }

  public init(from decoder: Decoder) throws {
    do {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      let kind = try container.decode(Kind.self, forKey: .type)
      try DiffBridgeStrictCoding.rejectUnknownKeys(from: decoder, allowed: kind.allowedKeys)
      switch kind {
      case .navigate:
        self = .navigate(
          DiffNavigationIntent(
            target: try container.decode(DiffNavigationTarget.self, forKey: .target))
        )
      case .copy:
        self = .copy(
          DiffCopyIntent(
            range: try container.decodeIfPresent(DiffSelectionAnchor.self, forKey: .range))
        )
      case .discardHunk:
        let intent = DiffHunkIntent(
          fileID: try container.decode(String.self, forKey: .fileID),
          hunkID: try container.decode(String.self, forKey: .hunkID)
        )
        self = .discardHunk(intent)
      case .selectFile:
        self = .selectFile(
          DiffFileSelectionIntent(
            path: try container.decode(RepositoryRelativePath.self, forKey: .path),
            origin: try container.decode(DiffFileRailSelectionOrigin.self, forKey: .origin),
            revision: try container.decodeIfPresent(Int.self, forKey: .revision) ?? 0
          )
        )
      case .changeFileRailFilter:
        self = .changeFileRailFilter(
          try DiffFileRailFilterState(
            filterText: container.decode(String.self, forKey: .filterText),
            origin: container.decode(DiffFileRailSelectionOrigin.self, forKey: .origin),
            revision: container.decodeIfPresent(Int.self, forKey: .revision) ?? 0
          )
        )
      case .invokeFileAction:
        self = .invokeFileAction(
          DiffFileActionIntent(
            actionID: try container.decode(DiffOpaqueActionID.self, forKey: .actionID))
        )
      case .requestFileDiff:
        self = .requestFileDiff(
          DiffFileDiffRequestIntent(
            path: try container.decode(RepositoryRelativePath.self, forKey: .path))
        )
      case .requestCommentChip:
        self = .requestCommentChip(
          DiffCommentChipIntent(
            mutationID: try container.decode(String.self, forKey: .mutationID),
            commentID: try container.decode(String.self, forKey: .commentID),
            range: try container.decode(DiffSelectionAnchor.self, forKey: .range),
            commentText: try container.decode(String.self, forKey: .commentText)
          )
        )
      case .updateCommentChip:
        self = .updateCommentChip(
          DiffCommentUpdateIntent(
            mutationID: try container.decode(String.self, forKey: .mutationID),
            commentID: try container.decode(String.self, forKey: .commentID),
            commentText: try container.decode(String.self, forKey: .commentText)))
      case .removeCommentChip:
        self = .removeCommentChip(
          DiffCommentRemoveIntent(
            mutationID: try container.decode(String.self, forKey: .mutationID),
            commentID: try container.decode(String.self, forKey: .commentID)))
      case .setCommentEditorFocus:
        self = .setCommentEditorFocus(try container.decode(Bool.self, forKey: .isFocused))
      case .refreshChangesPane:
        self = .refreshChangesPane
      case .selectChangesPaneSourceMode:
        self = .selectChangesPaneSourceMode(
          ChangesPaneSourceModeIntent(
            mode: try container.decode(ChangesPaneDiffMode.self, forKey: .mode),
            revision: try container.decodeIfPresent(Int.self, forKey: .revision) ?? 0))
      case .setChangesPaneFileRailVisibility:
        self = .setChangesPaneFileRailVisibility(
          ChangesPaneFileRailVisibilityIntent(
            isVisible: try container.decode(Bool.self, forKey: .isVisible),
            revision: try container.decodeIfPresent(Int.self, forKey: .revision) ?? 0))
      case .retryChangesPane:
        self = .retryChangesPane
      }
    } catch {
      throw DiffBridgePayloadCodingError.invalidPayload
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .navigate(let intent):
      try container.encode(Kind.navigate, forKey: .type)
      try container.encode(intent.target, forKey: .target)
    case .copy(let intent):
      try container.encode(Kind.copy, forKey: .type)
      try container.encodeIfPresent(intent.range, forKey: .range)
    case .selectFile(let intent):
      try container.encode(Kind.selectFile, forKey: .type)
      try container.encode(intent.path, forKey: .path)
      try container.encode(intent.origin, forKey: .origin)
      try container.encode(intent.revision, forKey: .revision)
    case .changeFileRailFilter(let state):
      try container.encode(Kind.changeFileRailFilter, forKey: .type)
      try container.encode(state.filterText, forKey: .filterText)
      try container.encode(state.origin, forKey: .origin)
      try container.encode(state.revision, forKey: .revision)
    case .invokeFileAction(let intent):
      try container.encode(Kind.invokeFileAction, forKey: .type)
      try container.encode(intent.actionID, forKey: .actionID)
    case .requestFileDiff(let intent):
      try container.encode(Kind.requestFileDiff, forKey: .type)
      try container.encode(intent.path, forKey: .path)
    case .discardHunk(let intent):
      try encodeHunk(intent, kind: .discardHunk, into: &container)
    case .requestCommentChip(let intent):
      try container.encode(Kind.requestCommentChip, forKey: .type)
      try container.encode(intent.range, forKey: .range)
      try container.encode(intent.mutationID, forKey: .mutationID)
      try container.encode(intent.commentID, forKey: .commentID)
      try container.encode(intent.commentText, forKey: .commentText)
    case .updateCommentChip(let intent):
      try container.encode(Kind.updateCommentChip, forKey: .type)
      try container.encode(intent.mutationID, forKey: .mutationID)
      try container.encode(intent.commentID, forKey: .commentID)
      try container.encode(intent.commentText, forKey: .commentText)
    case .removeCommentChip(let intent):
      try container.encode(Kind.removeCommentChip, forKey: .type)
      try container.encode(intent.mutationID, forKey: .mutationID)
      try container.encode(intent.commentID, forKey: .commentID)
    case .setCommentEditorFocus(let isFocused):
      try container.encode(Kind.setCommentEditorFocus, forKey: .type)
      try container.encode(isFocused, forKey: .isFocused)
    case .refreshChangesPane:
      try container.encode(Kind.refreshChangesPane, forKey: .type)
    case .selectChangesPaneSourceMode(let intent):
      try container.encode(Kind.selectChangesPaneSourceMode, forKey: .type)
      try container.encode(intent.mode, forKey: .mode)
      try container.encode(intent.revision, forKey: .revision)
    case .setChangesPaneFileRailVisibility(let intent):
      try container.encode(Kind.setChangesPaneFileRailVisibility, forKey: .type)
      try container.encode(intent.isVisible, forKey: .isVisible)
      try container.encode(intent.revision, forKey: .revision)
    case .retryChangesPane:
      try container.encode(Kind.retryChangesPane, forKey: .type)
    }
  }

  private func encodeHunk(
    _ intent: DiffHunkIntent,
    kind: Kind,
    into container: inout KeyedEncodingContainer<CodingKeys>
  ) throws {
    try container.encode(kind, forKey: .type)
    try container.encode(intent.fileID, forKey: .fileID)
    try container.encode(intent.hunkID, forKey: .hunkID)
  }
}

extension DiffRendererIntent.Kind {
  fileprivate var allowedKeys: Set<String> {
    switch self {
    case .navigate: ["type", "target"]
    case .copy: ["type", "range"]
    case .discardHunk: ["type", "fileID", "hunkID"]
    case .selectFile: ["type", "path", "origin", "revision"]
    case .changeFileRailFilter: ["type", "filterText", "origin", "revision"]
    case .invokeFileAction: ["type", "actionID"]
    case .requestFileDiff: ["type", "path"]
    case .requestCommentChip: ["type", "mutationID", "commentID", "range", "commentText"]
    case .updateCommentChip: ["type", "mutationID", "commentID", "commentText"]
    case .removeCommentChip: ["type", "mutationID", "commentID"]
    case .setCommentEditorFocus: ["type", "isFocused"]
    case .refreshChangesPane, .retryChangesPane: ["type"]
    case .selectChangesPaneSourceMode: ["type", "mode", "revision"]
    case .setChangesPaneFileRailVisibility: ["type", "isVisible", "revision"]
    }
  }
}
