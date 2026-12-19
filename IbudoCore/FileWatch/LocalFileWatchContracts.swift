import Foundation

public enum LocalFileWatchValidationError: Error, Equatable, Sendable {
  case emptyPath
  case remotePath
  case relativePath
  case nulByte
  case malformedPath
  case nonNormalizablePath
  case outsideRoot
}

public struct LocalFileWatchGeneration: Sendable, Codable, Equatable, Hashable, Comparable {
  public let rawValue: Int

  public static let initial = LocalFileWatchGeneration(0)

  public init(_ rawValue: Int) {
    self.rawValue = rawValue
  }

  public func next() -> LocalFileWatchGeneration {
    LocalFileWatchGeneration(rawValue + 1)
  }

  public static func < (lhs: LocalFileWatchGeneration, rhs: LocalFileWatchGeneration) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

public struct LocalFileTreeWatchScope: Sendable, Codable, Equatable, Hashable {
  public let workspaceID: WorkspaceID
  public let workspaceTabID: WorkspaceTabID
  public let rootPath: String
  public let sourcePaneContentID: PaneContentID

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    rootPath: String,
    sourcePaneContentID: PaneContentID
  ) throws {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.rootPath = try LocalFileWatchPathPolicy.validateLocalAbsolutePath(rootPath)
    self.sourcePaneContentID = sourcePaneContentID
  }

  private enum CodingKeys: String, CodingKey {
    case workspaceID
    case workspaceTabID
    case rootPath
    case sourcePaneContentID
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    try self.init(
      workspaceID: try container.decode(WorkspaceID.self, forKey: .workspaceID),
      workspaceTabID: try container.decode(WorkspaceTabID.self, forKey: .workspaceTabID),
      rootPath: try container.decode(String.self, forKey: .rootPath),
      sourcePaneContentID: try container.decode(PaneContentID.self, forKey: .sourcePaneContentID)
    )
  }
}

public struct LocalFilePreviewWatchScope: Sendable, Codable, Equatable, Hashable {
  public let workspaceID: WorkspaceID
  public let workspaceTabID: WorkspaceTabID
  public let paneID: PaneContentID
  public let context: FilePreviewPaneContext
  public let recoveryRootPath: String

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    context: FilePreviewPaneContext,
    recoveryRootPath: String
  ) throws {
    let normalizedRecoveryRoot = try LocalFileWatchPathPolicy.validateLocalAbsolutePath(
      recoveryRootPath)
    guard
      LocalFileWatchPathPolicy.isLexicallyContained(
        path: context.location.path,
        root: normalizedRecoveryRoot
      )
    else {
      throw LocalFileWatchValidationError.outsideRoot
    }

    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.paneID = paneID
    self.context = context
    self.recoveryRootPath = normalizedRecoveryRoot
  }

  public var watchedFilePath: String {
    context.location.path
  }

  public var watchedParentPath: String {
    LocalFileWatchPathPolicy.parentPath(of: watchedFilePath)
  }

  public static func == (lhs: LocalFilePreviewWatchScope, rhs: LocalFilePreviewWatchScope)
    -> Bool
  {
    lhs.workspaceID == rhs.workspaceID
      && lhs.workspaceTabID == rhs.workspaceTabID
      && lhs.paneID == rhs.paneID
      && lhs.context.location == rhs.context.location
      && lhs.recoveryRootPath == rhs.recoveryRootPath
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(workspaceID)
    hasher.combine(workspaceTabID)
    hasher.combine(paneID)
    hasher.combine(context.location)
    hasher.combine(recoveryRootPath)
  }

  private enum CodingKeys: String, CodingKey {
    case workspaceID
    case workspaceTabID
    case paneID
    case context
    case recoveryRootPath
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    try self.init(
      workspaceID: try container.decode(WorkspaceID.self, forKey: .workspaceID),
      workspaceTabID: try container.decode(WorkspaceTabID.self, forKey: .workspaceTabID),
      paneID: try container.decode(PaneContentID.self, forKey: .paneID),
      context: try container.decode(FilePreviewPaneContext.self, forKey: .context),
      recoveryRootPath: try container.decode(String.self, forKey: .recoveryRootPath)
    )
  }
}

public enum LocalFileWatchScope: Sendable, Codable, Equatable, Hashable {
  case treeRoot(LocalFileTreeWatchScope)
  case previewPane(LocalFilePreviewWatchScope)

  public static func treeRoot(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    rootPath: String,
    sourcePaneContentID: PaneContentID
  ) throws -> LocalFileWatchScope {
    try .treeRoot(
      LocalFileTreeWatchScope(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        rootPath: rootPath,
        sourcePaneContentID: sourcePaneContentID
      ))
  }

  public static func previewPane(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    context: FilePreviewPaneContext,
    recoveryRootPath: String
  ) throws -> LocalFileWatchScope {
    try .previewPane(
      LocalFilePreviewWatchScope(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        context: context,
        recoveryRootPath: recoveryRootPath
      ))
  }

  public var workspaceID: WorkspaceID {
    switch self {
    case .treeRoot(let scope):
      scope.workspaceID
    case .previewPane(let scope):
      scope.workspaceID
    }
  }

  public var workspaceTabID: WorkspaceTabID {
    switch self {
    case .treeRoot(let scope):
      scope.workspaceTabID
    case .previewPane(let scope):
      scope.workspaceTabID
    }
  }

  public var watchRootPath: String {
    switch self {
    case .treeRoot(let scope):
      scope.rootPath
    case .previewPane(let scope):
      scope.recoveryRootPath
    }
  }
}

public enum LocalFileWatchEventKind: String, CaseIterable, Sendable, Codable, Equatable, Hashable {
  case changed
  case created
  case removed
  case directoryChanges
  case rescan
  case unknown

  public var requiresRescanFallback: Bool {
    self == .rescan
  }
}

public struct LocalFileWatchEvent: Sendable, Codable, Equatable, Hashable {
  public let scope: LocalFileWatchScope
  public let kind: LocalFileWatchEventKind
  public let changedPaths: [String]
  public let invalidatedDirectories: [String]
  public let generation: LocalFileWatchGeneration
  public let emittedAt: Date?

  public init(
    scope: LocalFileWatchScope,
    kind: LocalFileWatchEventKind,
    changedPaths: [String],
    invalidatedDirectories: [String] = [],
    generation: LocalFileWatchGeneration,
    emittedAt: Date? = nil
  ) throws {
    self.scope = scope
    self.kind = kind
    self.changedPaths = try changedPaths.map { changedPath in
      try LocalFileWatchPathPolicy.validateEventPath(changedPath, in: scope)
    }
    self.invalidatedDirectories = try invalidatedDirectories.map {
      try LocalFileWatchPathPolicy.validateEventPath($0, in: scope)
    }
    self.generation = generation
    self.emittedAt = emittedAt
  }

  public func invalidatesDirectory(at path: String) -> Bool {
    invalidatedDirectories.contains {
      LocalFileWatchPathPolicy.isLexicallyContained(path: path, root: $0)
    }
  }

  private enum CodingKeys: String, CodingKey {
    case scope
    case kind
    case changedPaths
    case invalidatedDirectories
    case generation
    case emittedAt
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    try self.init(
      scope: try container.decode(LocalFileWatchScope.self, forKey: .scope),
      kind: try container.decode(LocalFileWatchEventKind.self, forKey: .kind),
      changedPaths: try container.decode([String].self, forKey: .changedPaths),
      invalidatedDirectories: try container.decodeIfPresent(
        [String].self, forKey: .invalidatedDirectories) ?? [],
      generation: try container.decode(LocalFileWatchGeneration.self, forKey: .generation),
      emittedAt: try container.decodeIfPresent(Date.self, forKey: .emittedAt)
    )
  }
}

public enum LocalFileWatchFailureReason: String, CaseIterable, Sendable, Codable, Equatable,
  Hashable
{
  case startFailed
  case streamFailed
  case invalidPath
  case unavailable
}

public struct LocalFileWatchFailure: Sendable, Codable, Equatable, Hashable {
  public let scope: LocalFileWatchScope
  public let reason: LocalFileWatchFailureReason
  public let diagnosticCode: String
  public let message: String

  public init(
    scope: LocalFileWatchScope,
    reason: LocalFileWatchFailureReason,
    diagnosticCode: String,
    message: String
  ) {
    self.scope = scope
    self.reason = reason
    self.diagnosticCode = diagnosticCode
    self.message = message
  }
}

enum LocalFileWatchPathPolicy {
  static func validateLocalAbsolutePath(_ path: String) throws -> String {
    do {
      return try FileTreePolicy.validateLocalAbsolutePath(path)
    } catch FileTreePathValidationError.emptyPath {
      throw LocalFileWatchValidationError.emptyPath
    } catch FileTreePathValidationError.remotePath {
      throw LocalFileWatchValidationError.remotePath
    } catch FileTreePathValidationError.relativePath {
      throw LocalFileWatchValidationError.relativePath
    } catch FileTreePathValidationError.nulByte {
      throw LocalFileWatchValidationError.nulByte
    } catch FileTreePathValidationError.malformedPath {
      throw LocalFileWatchValidationError.malformedPath
    } catch FileTreePathValidationError.outsideRoot {
      throw LocalFileWatchValidationError.outsideRoot
    } catch {
      throw LocalFileWatchValidationError.nonNormalizablePath
    }
  }

  static func validateEventPath(_ path: String, in scope: LocalFileWatchScope) throws -> String {
    let normalizedPath = try validateLocalAbsolutePath(path)

    switch scope {
    case .treeRoot(let treeScope):
      guard isLexicallyContained(path: normalizedPath, root: treeScope.rootPath) else {
        throw LocalFileWatchValidationError.outsideRoot
      }
    case .previewPane(let previewScope):
      guard previewScope.implicates(normalizedPath) else {
        throw LocalFileWatchValidationError.outsideRoot
      }
    }

    return normalizedPath
  }

  static func isLexicallyContained(path: String, root: String) -> Bool {
    root == "/" || path == root || path.hasPrefix(root + "/")
  }

  static func parentPath(of path: String) -> String {
    guard path != "/" else {
      return "/"
    }

    let components = path.split(separator: "/")
    guard components.count > 1 else {
      return "/"
    }

    return "/" + components.dropLast().joined(separator: "/")
  }
}

extension FilePreviewLocation {
  /// Local previews watch their workspace root; remote previews watch only the file's directory.
  public var previewWatchRootPath: String {
    switch self {
    case .local(let location):
      location.rootPath ?? LocalFileWatchPathPolicy.parentPath(of: location.path)
    case .remote(let location):
      LocalFileWatchPathPolicy.parentPath(of: location.path)
    }
  }
}

extension LocalFilePreviewWatchScope {
  func implicates(_ path: String) -> Bool {
    path == watchedFilePath
      || (LocalFileWatchPathPolicy.isLexicallyContained(path: path, root: recoveryRootPath)
        && LocalFileWatchPathPolicy.isLexicallyContained(path: watchedFilePath, root: path))
  }
}
