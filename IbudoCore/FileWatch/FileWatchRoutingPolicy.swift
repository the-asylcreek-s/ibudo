import Foundation

public struct FileWatchTreeRefreshKey: Sendable, Codable, Equatable, Hashable {
  public let workspaceID: WorkspaceID
  public let workspaceTabID: WorkspaceTabID
  public let panelMode: PanelModeID
  public let rootPath: String
  public let directoryPath: String
  public let sourcePaneContentID: PaneContentID

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    panelMode: PanelModeID,
    rootPath: String,
    directoryPath: String,
    sourcePaneContentID: PaneContentID
  ) throws {
    let normalizedRoot = try FileTreePolicy.validateLocalAbsolutePath(rootPath)
    let normalizedDirectory = try FileTreePolicy.validateLocalAbsolutePath(directoryPath)
    guard try FileTreePolicy.isLexicallyContained(path: normalizedDirectory, root: normalizedRoot)
    else {
      throw FileTreePathValidationError.outsideRoot
    }

    self.init(
      validatedWorkspaceID: workspaceID,
      validatedWorkspaceTabID: workspaceTabID,
      validatedPanelMode: panelMode,
      validatedRootPath: normalizedRoot,
      validatedDirectoryPath: normalizedDirectory,
      validatedSourcePaneContentID: sourcePaneContentID
    )
  }

  fileprivate init(
    validatedWorkspaceID workspaceID: WorkspaceID,
    validatedWorkspaceTabID workspaceTabID: WorkspaceTabID,
    validatedPanelMode panelMode: PanelModeID,
    validatedRootPath rootPath: String,
    validatedDirectoryPath directoryPath: String,
    validatedSourcePaneContentID sourcePaneContentID: PaneContentID
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.panelMode = panelMode
    self.rootPath = rootPath
    self.directoryPath = directoryPath
    self.sourcePaneContentID = sourcePaneContentID
  }

  private enum CodingKeys: String, CodingKey {
    case workspaceID
    case workspaceTabID
    case panelMode
    case rootPath
    case directoryPath
    case sourcePaneContentID
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let panelModeRawValue = try container.decode(String.self, forKey: .panelMode)
    guard let panelMode = PanelModeID(rawValue: panelModeRawValue) else {
      throw DecodingError.dataCorruptedError(
        forKey: .panelMode,
        in: container,
        debugDescription: "Unknown file watch panel mode"
      )
    }

    try self.init(
      workspaceID: try container.decode(WorkspaceID.self, forKey: .workspaceID),
      workspaceTabID: try container.decode(WorkspaceTabID.self, forKey: .workspaceTabID),
      panelMode: panelMode,
      rootPath: try container.decode(String.self, forKey: .rootPath),
      directoryPath: try container.decode(String.self, forKey: .directoryPath),
      sourcePaneContentID: try container.decode(PaneContentID.self, forKey: .sourcePaneContentID)
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)

    try container.encode(workspaceID, forKey: .workspaceID)
    try container.encode(workspaceTabID, forKey: .workspaceTabID)
    try container.encode(panelMode.rawValue, forKey: .panelMode)
    try container.encode(rootPath, forKey: .rootPath)
    try container.encode(directoryPath, forKey: .directoryPath)
    try container.encode(sourcePaneContentID, forKey: .sourcePaneContentID)
  }
}

public struct FileWatchPreviewRefreshKey: Sendable, Codable, Equatable, Hashable {
  public let workspaceID: WorkspaceID
  public let workspaceTabID: WorkspaceTabID
  public let paneID: PaneContentID
  public let location: LocalFileLocation

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    location: LocalFileLocation
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.paneID = paneID
    self.location = location
  }
}

public struct FileWatchTreeRoutingDecision: Sendable, Codable, Equatable, Hashable {
  public let refreshKeys: [FileWatchTreeRefreshKey]

  public init(refreshKeys: [FileWatchTreeRefreshKey]) {
    self.refreshKeys = refreshKeys
  }
}

public struct FileWatchPreviewRoutingDecision: Sendable, Codable, Equatable, Hashable {
  public let refreshKeys: [FileWatchPreviewRefreshKey]

  public init(refreshKeys: [FileWatchPreviewRefreshKey]) {
    self.refreshKeys = refreshKeys
  }
}

public enum FileWatchRoutingPolicy {
  public static func routeTreeEvent(
    _ event: LocalFileWatchEvent,
    panelState: FileTreePanelState
  ) -> FileWatchTreeRoutingDecision {
    guard
      case .treeRoot(let scope) = event.scope,
      let rootContext = panelState.rootContext, !rootContext.isRemote,
      rootContext.workspaceID == scope.workspaceID,
      rootContext.workspaceTabID == scope.workspaceTabID,
      rootContext.rootPath == scope.rootPath,
      rootContext.sourcePaneContentID == scope.sourcePaneContentID
    else {
      return FileWatchTreeRoutingDecision(refreshKeys: [])
    }

    let loadedDirectories = loadedDirectoryPaths(in: panelState)
    let directoryPaths: [String]

    if event.kind == .directoryChanges {
      let invalidatedExpandedDirectories: [String] = event.invalidatedDirectories.isEmpty
        ? [] : panelState.expandedEntryIDs.compactMap { entryID in
          let path = absolutePath(rootPath: scope.rootPath, entryID: entryID)
          return event.invalidatesDirectory(at: path) ? path : nil
        }
      directoryPaths = (event.changedPaths + invalidatedExpandedDirectories).filter { path in
        path == scope.rootPath || FileTreePolicy.isExpandedDirectoryPath(
          path, rootPath: scope.rootPath, expandedEntryIDs: panelState.expandedEntryIDs)
      }.sorted()
    } else if requiresTreeRescanFallback(event, rootPath: scope.rootPath) {
      directoryPaths = rescanDirectoryPaths(
        panelState: panelState,
        loadedDirectories: loadedDirectories
      )
    } else {
      directoryPaths = event.changedPaths.compactMap { changedPath in
        routedDirectoryPath(
          for: changedPath,
          eventKind: event.kind,
          rootPath: scope.rootPath,
          panelState: panelState,
          loadedDirectories: loadedDirectories
        )
      }
    }

    return FileWatchTreeRoutingDecision(
      refreshKeys: unique(directoryPaths).map { directoryPath in
        FileWatchTreeRefreshKey(
          validatedWorkspaceID: scope.workspaceID,
          validatedWorkspaceTabID: scope.workspaceTabID,
          validatedPanelMode: .files,
          validatedRootPath: scope.rootPath,
          validatedDirectoryPath: directoryPath,
          validatedSourcePaneContentID: scope.sourcePaneContentID
        )
      })
  }

  public static func routePreviewEvent(
    _ event: LocalFileWatchEvent
  ) -> FileWatchPreviewRoutingDecision {
    guard case .previewPane(let scope) = event.scope,
      let location = scope.context.location.local else {
      return FileWatchPreviewRoutingDecision(refreshKeys: [])
    }

    guard event.kind.requiresRescanFallback || event.changedPaths.contains(where: scope.implicates)
    else {
      return FileWatchPreviewRoutingDecision(refreshKeys: [])
    }

    return FileWatchPreviewRoutingDecision(refreshKeys: [
      FileWatchPreviewRefreshKey(
        workspaceID: scope.workspaceID,
        workspaceTabID: scope.workspaceTabID,
        paneID: scope.paneID,
        location: location
      )
    ])
  }

  private static func routedDirectoryPath(
    for changedPath: String,
    eventKind: LocalFileWatchEventKind,
    rootPath: String,
    panelState: FileTreePanelState,
    loadedDirectories: Set<String>
  ) -> String? {
    if eventKind == .changed,
      isLoadedOrExpandedDirectory(
        changedPath,
        rootPath: rootPath,
        panelState: panelState,
        loadedDirectories: loadedDirectories
      )
    {
      return changedPath
    }

    return nearestLoadedAncestorPath(
      for: LocalFileWatchPathPolicy.parentPath(of: changedPath),
      rootPath: rootPath,
      loadedDirectories: loadedDirectories
    )
  }

  private static func rescanDirectoryPaths(
    panelState: FileTreePanelState,
    loadedDirectories: Set<String>
  ) -> [String] {
    guard let rootContext = panelState.rootContext else {
      return []
    }

    let expandedLoadedDirectories = panelState.expandedEntryIDs.compactMap { entryID -> String? in
      let directoryPath = absolutePath(rootPath: rootContext.rootPath, entryID: entryID)
      guard loadedDirectories.contains(directoryPath) else {
        return nil
      }
      return directoryPath
    }

    return [rootContext.rootPath] + expandedLoadedDirectories.sorted()
  }

  private static func isLoadedOrExpandedDirectory(
    _ path: String,
    rootPath: String,
    panelState: FileTreePanelState,
    loadedDirectories: Set<String>
  ) -> Bool {
    if loadedDirectories.contains(path) {
      return true
    }

    guard let entryID = try? FileTreePolicy.entryID(rootPath: rootPath, absolutePath: path) else {
      return false
    }

    return panelState.expandedEntryIDs.contains(entryID)
  }

  private static func nearestLoadedAncestorPath(
    for path: String,
    rootPath: String,
    loadedDirectories: Set<String>
  ) -> String? {
    var candidate = path

    while LocalFileWatchPathPolicy.isLexicallyContained(path: candidate, root: rootPath) {
      if loadedDirectories.contains(candidate) {
        return candidate
      }

      guard candidate != rootPath, candidate != "/" else {
        break
      }

      candidate = LocalFileWatchPathPolicy.parentPath(of: candidate)
    }

    return loadedDirectories.contains(rootPath) ? rootPath : nil
  }

  private static func requiresTreeRescanFallback(
    _ event: LocalFileWatchEvent,
    rootPath: String
  ) -> Bool {
    if event.kind.requiresRescanFallback {
      return true
    }
    guard event.kind == .changed || event.kind == .unknown else {
      return false
    }
    return event.changedPaths.contains(rootPath)
  }

  private static func loadedDirectoryPaths(in panelState: FileTreePanelState) -> Set<String> {
    Set(
      panelState.directoryStates.compactMap { directoryPath, state in
        if case .loaded = state {
          return directoryPath
        }
        return nil
      })
  }

  private static func absolutePath(rootPath: String, entryID: FileTreeEntryID) -> String {
    guard !entryID.rawValue.isEmpty else {
      return rootPath
    }

    return rootPath == "/" ? "/" + entryID.rawValue : rootPath + "/" + entryID.rawValue
  }

  private static func unique(_ paths: [String]) -> [String] {
    var seen: Set<String> = []
    var result: [String] = []

    for path in paths where seen.insert(path).inserted {
      result.append(path)
    }

    return result
  }
}
