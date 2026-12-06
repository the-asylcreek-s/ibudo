import Foundation

public enum DiffPaneDisplayMode: String, Sendable, Codable, Equatable, CaseIterable {
  case unified
}

public enum DiffPaneFileRailStateError: Error, Sendable, Equatable {
  case filterTooLong
  case invalidFilter
}

public struct DiffPaneFileRailState: Sendable, Codable, Equatable {
  public static let `default` = DiffPaneFileRailState(validatedIsVisible: false, filterText: "")
  public static let maximumFilterLength = 256
  public static let focusedFileThreshold = 35

  public let isVisible: Bool
  public let filterText: String

  public init(isVisible: Bool, filterText: String) throws {
    let filterText = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard filterText.count <= Self.maximumFilterLength else {
      throw DiffPaneFileRailStateError.filterTooLong
    }
    guard filterText.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
    else {
      throw DiffPaneFileRailStateError.invalidFilter
    }
    self.isVisible = isVisible
    self.filterText = filterText
  }

  private init(validatedIsVisible: Bool, filterText: String) {
    isVisible = validatedIsVisible
    self.filterText = filterText
  }

  public static func initial(fileCount: Int) -> Self {
    Self(validatedIsVisible: fileCount > focusedFileThreshold, filterText: "")
  }

  private enum CodingKeys: String, CodingKey {
    case isVisible
    case filterText
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      isVisible: container.decode(Bool.self, forKey: .isVisible),
      filterText: container.decode(String.self, forKey: .filterText)
    )
  }
}

public struct DiffPaneRendererRestoreState: Sendable, Codable, Equatable {
  public var values: [String: String]

  public init(values: [String: String] = [:]) {
    self.values = values
  }
}

public struct DiffPaneContext: Sendable, Codable, Equatable {
  public let repoRoot: String
  public let repositoryID: GitRepositoryID
  public let sourceWorkspaceID: WorkspaceID
  public let sourceWorkspaceTabID: WorkspaceTabID
  public let sourcePaneContentID: PaneContentID
  public let openedFromPanelMode: PanelModeID
  public let selectedFile: String?
  public let displayMode: DiffPaneDisplayMode
  public let fileRailState: DiffPaneFileRailState
  public let rendererRestoreState: DiffPaneRendererRestoreState
  public let capturedSource: CapturedDiffSource

  public init(
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil,
    sourceWorkspaceID: WorkspaceID,
    sourceWorkspaceTabID: WorkspaceTabID,
    sourcePaneContentID: PaneContentID,
    openedFromPanelMode: PanelModeID = .git,
    selectedFile: String? = nil,
    displayMode: DiffPaneDisplayMode = .unified,
    fileRailState: DiffPaneFileRailState = .default,
    rendererRestoreState: DiffPaneRendererRestoreState = DiffPaneRendererRestoreState(),
    capturedSource: CapturedDiffSource? = nil
  ) {
    let identity = repositoryID ?? GitRepositoryID(root: repoRoot)
    let canonicalRoot = identity.root
    self.repoRoot = canonicalRoot
    self.repositoryID = identity
    self.sourceWorkspaceID = sourceWorkspaceID
    self.sourceWorkspaceTabID = sourceWorkspaceTabID
    self.sourcePaneContentID = sourcePaneContentID
    self.openedFromPanelMode = openedFromPanelMode
    self.selectedFile = selectedFile
    self.displayMode = displayMode
    self.fileRailState = fileRailState
    self.rendererRestoreState = rendererRestoreState
    self.capturedSource = capturedSource ?? .uncommitted
  }

  public func hasSameStableIdentity(as other: DiffPaneContext) -> Bool {
    repositoryID == other.repositoryID
      && sourceWorkspaceID == other.sourceWorkspaceID
      && sourceWorkspaceTabID == other.sourceWorkspaceTabID
      && capturedSource.hasSameStableIdentity(as: other.capturedSource)
  }

  public func replacingSelectedFile(_ selectedFile: String?) -> Self {
    Self(
      repoRoot: repoRoot,
      repositoryID: repositoryID,
      sourceWorkspaceID: sourceWorkspaceID,
      sourceWorkspaceTabID: sourceWorkspaceTabID,
      sourcePaneContentID: sourcePaneContentID,
      openedFromPanelMode: openedFromPanelMode,
      selectedFile: selectedFile,
      displayMode: displayMode,
      fileRailState: fileRailState,
      rendererRestoreState: rendererRestoreState,
      capturedSource: capturedSource
    )
  }

  public func replacingDisplayMode(_ displayMode: DiffPaneDisplayMode) -> Self {
    replacing(displayMode: displayMode)
  }

  public func replacingFileRailState(_ fileRailState: DiffPaneFileRailState) -> Self {
    replacing(fileRailState: fileRailState)
  }

  public func replacingRendererRestoreState(
    _ rendererRestoreState: DiffPaneRendererRestoreState
  ) -> Self {
    replacing(rendererRestoreState: rendererRestoreState)
  }

  public func replacingCapturedSource(_ capturedSource: CapturedDiffSource) -> Self {
    replacing(capturedSource: capturedSource)
  }

  private func replacing(
    displayMode: DiffPaneDisplayMode? = nil,
    fileRailState: DiffPaneFileRailState? = nil,
    rendererRestoreState: DiffPaneRendererRestoreState? = nil,
    capturedSource: CapturedDiffSource? = nil
  ) -> Self {
    Self(
      repoRoot: repoRoot,
      repositoryID: repositoryID,
      sourceWorkspaceID: sourceWorkspaceID,
      sourceWorkspaceTabID: sourceWorkspaceTabID,
      sourcePaneContentID: sourcePaneContentID,
      openedFromPanelMode: openedFromPanelMode,
      selectedFile: selectedFile,
      displayMode: displayMode ?? self.displayMode,
      fileRailState: fileRailState ?? self.fileRailState,
      rendererRestoreState: rendererRestoreState ?? self.rendererRestoreState,
      capturedSource: capturedSource ?? self.capturedSource
    )
  }

  private enum CodingKeys: String, CodingKey {
    case repoRoot
    case repositoryID
    case sourceWorkspaceID
    case sourceWorkspaceTabID
    case sourcePaneContentID
    case openedFromPanelMode
    case selectedFile
    case displayMode
    case fileRailState
    case rendererRestoreState
    case capturedSource
  }

  public init(from decoder: Decoder) throws {
    // A pre-IBD-357 `diffMode` key (working_tree/staged) is ignored: both read as uncommitted.
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      repoRoot: try container.decode(String.self, forKey: .repoRoot),
      repositoryID: try container.decodeIfPresent(GitRepositoryID.self, forKey: .repositoryID),
      sourceWorkspaceID: try container.decode(WorkspaceID.self, forKey: .sourceWorkspaceID),
      sourceWorkspaceTabID: try container.decode(
        WorkspaceTabID.self, forKey: .sourceWorkspaceTabID),
      sourcePaneContentID: try container.decode(PaneContentID.self, forKey: .sourcePaneContentID),
      openedFromPanelMode: try container.decode(PanelModeID.self, forKey: .openedFromPanelMode),
      selectedFile: try container.decodeIfPresent(String.self, forKey: .selectedFile),
      displayMode: try container.decode(DiffPaneDisplayMode.self, forKey: .displayMode),
      fileRailState: try container.decodeIfPresent(
        DiffPaneFileRailState.self, forKey: .fileRailState) ?? .default,
      rendererRestoreState: try container.decode(
        DiffPaneRendererRestoreState.self, forKey: .rendererRestoreState),
      capturedSource: try container.decodeIfPresent(
        CapturedDiffSource.self, forKey: .capturedSource
      ) ?? .uncommitted
    )
  }
}

extension GitChangedFile {
  /// The lanes this path shows in the Uncommitted scope, staged first.
  /// A conflicted path shows once; its conflict view replaces lane diffs.
  public var uncommittedLanes: [DiffLaneIdentity] {
    guard status != .ignored, stagedState != .ignored, unstagedState != .ignored, bucket != .ignored
    else { return [] }
    if status == .conflicted || conflict != nil || stagedState == .conflicted
      || unstagedState == .conflicted
    {
      return [.unstaged]
    }
    var lanes: [DiffLaneIdentity] = []
    if stagedState != .none { lanes.append(.staged) }
    if unstagedState != .none || status == .untracked { lanes.append(.unstaged) }
    return lanes
  }

  public var isInUncommittedScope: Bool { !uncommittedLanes.isEmpty }
}
