import Foundation

public enum ChangesPaneDiffMode: String, Sendable, Codable, Equatable, Hashable, CaseIterable {
  case workingTree = "working_tree"
  case staged

  public var presentationLabel: String {
    switch self {
    case .workingTree: "Unstaged"
    case .staged: "Staged"
    }
  }
}

public enum ChangesPaneDisplayMode: String, Sendable, Codable, Equatable, CaseIterable {
  case unified
}

public enum ChangesPaneFileRailStateError: Error, Sendable, Equatable {
  case filterTooLong
  case invalidFilter
}

public struct ChangesPaneFileRailState: Sendable, Codable, Equatable {
  public static let `default` = ChangesPaneFileRailState(validatedIsVisible: false, filterText: "")
  public static let maximumFilterLength = 256
  public static let focusedFileThreshold = 35

  public let isVisible: Bool
  public let filterText: String

  public init(isVisible: Bool, filterText: String) throws {
    let filterText = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard filterText.count <= Self.maximumFilterLength else {
      throw ChangesPaneFileRailStateError.filterTooLong
    }
    guard filterText.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
    else {
      throw ChangesPaneFileRailStateError.invalidFilter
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

public struct ChangesPaneRendererRestoreState: Sendable, Codable, Equatable {
  public var values: [String: String]

  public init(values: [String: String] = [:]) {
    self.values = values
  }
}

public struct ChangesPaneContext: Sendable, Codable, Equatable {
  public let repoRoot: String
  public let repositoryID: GitRepositoryID
  public let sourceWorkspaceID: WorkspaceID
  public let sourceWorkspaceTabID: WorkspaceTabID
  public let sourcePaneContentID: PaneContentID
  public let openedFromPanelMode: PanelModeID
  public let selectedFile: String?
  public let diffMode: ChangesPaneDiffMode
  public let displayMode: ChangesPaneDisplayMode
  public let fileRailState: ChangesPaneFileRailState
  public let rendererRestoreState: ChangesPaneRendererRestoreState
  public let capturedSource: CapturedDiffSource

  public init(
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil,
    sourceWorkspaceID: WorkspaceID,
    sourceWorkspaceTabID: WorkspaceTabID,
    sourcePaneContentID: PaneContentID,
    openedFromPanelMode: PanelModeID = .git,
    selectedFile: String? = nil,
    diffMode: ChangesPaneDiffMode = .workingTree,
    displayMode: ChangesPaneDisplayMode = .unified,
    fileRailState: ChangesPaneFileRailState = .default,
    rendererRestoreState: ChangesPaneRendererRestoreState = ChangesPaneRendererRestoreState(),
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
    let resolvedCapturedSource = capturedSource ?? .workingTree(diffMode)
    if case .workingTree(let sourceMode) = resolvedCapturedSource {
      self.diffMode = sourceMode
    } else {
      self.diffMode = diffMode
    }
    self.displayMode = displayMode
    self.fileRailState = fileRailState
    self.rendererRestoreState = rendererRestoreState
    self.capturedSource = resolvedCapturedSource
  }

  public func hasSameStableIdentity(as other: ChangesPaneContext) -> Bool {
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
      diffMode: diffMode,
      displayMode: displayMode,
      fileRailState: fileRailState,
      rendererRestoreState: rendererRestoreState,
      capturedSource: capturedSource
    )
  }

  public func replacingDiffMode(_ diffMode: ChangesPaneDiffMode) -> Self {
    replacing(
      diffMode: diffMode,
      capturedSource: capturedSource.replacingWorkingTreeMode(diffMode)
    )
  }

  public func replacingFileRailState(_ fileRailState: ChangesPaneFileRailState) -> Self {
    replacing(fileRailState: fileRailState)
  }

  public func replacingRendererRestoreState(
    _ rendererRestoreState: ChangesPaneRendererRestoreState
  ) -> Self {
    replacing(rendererRestoreState: rendererRestoreState)
  }

  public func replacingCapturedSource(_ capturedSource: CapturedDiffSource) -> Self {
    replacing(capturedSource: capturedSource)
  }

  private func replacing(
    diffMode: ChangesPaneDiffMode? = nil,
    fileRailState: ChangesPaneFileRailState? = nil,
    rendererRestoreState: ChangesPaneRendererRestoreState? = nil,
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
      diffMode: diffMode ?? self.diffMode,
      displayMode: displayMode,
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
    case diffMode
    case displayMode
    case fileRailState
    case rendererRestoreState
    case capturedSource
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let diffMode = try container.decode(ChangesPaneDiffMode.self, forKey: .diffMode)
    self.init(
      repoRoot: try container.decode(String.self, forKey: .repoRoot),
      repositoryID: try container.decodeIfPresent(GitRepositoryID.self, forKey: .repositoryID),
      sourceWorkspaceID: try container.decode(WorkspaceID.self, forKey: .sourceWorkspaceID),
      sourceWorkspaceTabID: try container.decode(
        WorkspaceTabID.self, forKey: .sourceWorkspaceTabID),
      sourcePaneContentID: try container.decode(PaneContentID.self, forKey: .sourcePaneContentID),
      openedFromPanelMode: try container.decode(PanelModeID.self, forKey: .openedFromPanelMode),
      selectedFile: try container.decodeIfPresent(String.self, forKey: .selectedFile),
      diffMode: diffMode,
      displayMode: try container.decode(ChangesPaneDisplayMode.self, forKey: .displayMode),
      fileRailState: try container.decodeIfPresent(
        ChangesPaneFileRailState.self, forKey: .fileRailState) ?? .default,
      rendererRestoreState: try container.decode(
        ChangesPaneRendererRestoreState.self, forKey: .rendererRestoreState),
      capturedSource: try container.decodeIfPresent(
        CapturedDiffSource.self, forKey: .capturedSource
      ) ?? .workingTree(diffMode)
    )
  }
}
