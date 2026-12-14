import Darwin
import Foundation
import IbudoCore

public struct LocalFileSearchIndexRequest: Sendable, Equatable {
  private let payload: Payload
  public var budget: FileSearchScannerBudget

  public init(
    rootIdentity: FileSearchRootIdentity,
    budget: FileSearchScannerBudget = FileSearchScannerBudget()
  ) {
    self.payload = .validated(rootIdentity)
    self.budget = budget
  }

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    rootPath: String,
    sourcePaneContentID: PaneContentID,
    rootGeneration: FileTreeContextGeneration = .initial,
    indexGeneration: FileSearchIndexGeneration = .initial,
    contentRevision: FileSearchContentRevision = .initial,
    budget: FileSearchScannerBudget = FileSearchScannerBudget()
  ) {
    self.payload = .raw(
      RawPayload(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        rootPath: rootPath,
        sourcePaneContentID: sourcePaneContentID,
        rootGeneration: rootGeneration,
        indexGeneration: indexGeneration,
        contentRevision: contentRevision
      )
    )
    self.budget = budget
  }

  public var rootIdentity: FileSearchRootIdentity? {
    guard case .validated(let identity) = payload else {
      return nil
    }
    return identity
  }

  public var workspaceID: WorkspaceID { rawPayload.workspaceID }
  public var workspaceTabID: WorkspaceTabID { rawPayload.workspaceTabID }
  public var rootPath: String { rawPayload.rootPath }
  public var sourcePaneContentID: PaneContentID { rawPayload.sourcePaneContentID }
  public var rootGeneration: FileTreeContextGeneration { rawPayload.rootGeneration }
  public var indexGeneration: FileSearchIndexGeneration { rawPayload.indexGeneration }
  public var contentRevision: FileSearchContentRevision { rawPayload.contentRevision }

  private var rawPayload: RawPayload {
    switch payload {
    case .validated(let identity):
      RawPayload(
        workspaceID: identity.workspaceID,
        workspaceTabID: identity.workspaceTabID,
        rootPath: identity.rootPath,
        sourcePaneContentID: identity.sourcePaneContentID,
        rootGeneration: identity.rootGeneration,
        indexGeneration: identity.indexGeneration,
        contentRevision: identity.contentRevision
      )
    case .raw(let rawPayload):
      rawPayload
    }
  }

  private enum Payload: Sendable, Equatable {
    case validated(FileSearchRootIdentity)
    case raw(RawPayload)
  }

  private struct RawPayload: Sendable, Equatable {
    var workspaceID: WorkspaceID
    var workspaceTabID: WorkspaceTabID
    var rootPath: String
    var sourcePaneContentID: PaneContentID
    var rootGeneration: FileTreeContextGeneration
    var indexGeneration: FileSearchIndexGeneration
    var contentRevision: FileSearchContentRevision
  }
}

public struct LocalFileSearchIndexResult: Sendable, Equatable {
  public var rootIdentity: FileSearchRootIdentity?
  public var records: [FileSearchRecord]
  public var status: FileSearchIndexStatus
  public var summary: FileSearchIndexSummary
  public var diagnostics: FileSearchDiagnostics

  public init(
    rootIdentity: FileSearchRootIdentity?,
    records: [FileSearchRecord],
    status: FileSearchIndexStatus,
    summary: FileSearchIndexSummary,
    diagnostics: FileSearchDiagnostics
  ) {
    self.rootIdentity = rootIdentity
    self.records = records
    self.status = status
    self.summary = summary
    self.diagnostics = diagnostics
  }
}

public struct LocalFileSearchFileInfo: Sendable, Equatable {
  public var path: String
  public var kind: FileTreeEntryKind
  public var byteSize: Int?
  public var modificationDate: Date?
  public var isReadable: Bool

  public init(
    path: String,
    kind: FileTreeEntryKind,
    byteSize: Int? = nil,
    modificationDate: Date? = nil,
    isReadable: Bool = true
  ) {
    self.path = path
    self.kind = kind
    self.byteSize = byteSize
    self.modificationDate = modificationDate
    self.isReadable = isReadable
  }
}

/// The entry type `readdir` reports without touching the entry.
public enum LocalFileSearchChildKind: Sendable, Equatable {
  case directory
  case file
  case symbolicLink
  case other
}

public protocol LocalFileSearchFileSystem: Sendable {
  func fileInfo(at path: String) throws -> LocalFileSearchFileInfo?
  func visitChildNames(
    at directoryPath: String,
    _ visitor: (_ childName: String) throws -> Bool
  ) throws
  /// Like `visitChildNames`, with the entry type when the file system reports it (`nil` if not).
  func visitChildren(
    at directoryPath: String,
    _ visitor: (_ childName: String, _ kind: LocalFileSearchChildKind?) throws -> Bool
  ) throws
  func resolvedPath(for path: String) -> String
  /// Whether anything exists at `path`, without following a final symlink.
  func pathExists(_ path: String) -> Bool
  /// The text of a small regular file, or `nil` if it is missing, not a regular file, or a symlink.
  func readTextFile(at path: String) -> String?
}

extension LocalFileSearchFileSystem {
  public func visitChildren(
    at directoryPath: String,
    _ visitor: (_ childName: String, _ kind: LocalFileSearchChildKind?) throws -> Bool
  ) throws {
    try visitChildNames(at: directoryPath) { try visitor($0, nil) }
  }
  public func pathExists(_ path: String) -> Bool { false }
  public func readTextFile(at path: String) -> String? { nil }
}

public protocol LocalFileSearchClock: Sendable {
  func nowMilliseconds() -> Int
}

public final class LocalFileSearchIndexService: @unchecked Sendable {
  private let fileSystem: LocalFileSearchFileSystem
  private let clock: LocalFileSearchClock
  private let globalIgnoreFile: String

  /// git's default core.excludesFile. A custom core.excludesFile is not read.
  public static var defaultGlobalIgnoreFile: String {
    let environment = ProcessInfo.processInfo.environment
    let configHome =
      environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 }
      ?? NSHomeDirectory() + "/.config"
    return configHome + "/git/ignore"
  }

  public init(
    fileSystem: LocalFileSearchFileSystem? = nil,
    clock: LocalFileSearchClock? = nil,
    globalIgnoreFile: String = LocalFileSearchIndexService.defaultGlobalIgnoreFile
  ) {
    self.fileSystem = fileSystem ?? FileManagerFileSearchFileSystem()
    self.clock = clock ?? SystemFileSearchClock()
    self.globalIgnoreFile = globalIgnoreFile
  }

  public func rebuild(_ request: LocalFileSearchIndexRequest) async -> LocalFileSearchIndexResult {
    let task = Task.detached(priority: .utility) {
      self.rebuildSynchronously(request)
    }
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private func rebuildSynchronously(_ request: LocalFileSearchIndexRequest) -> LocalFileSearchIndexResult {
    let executedOnMainThread = Thread.isMainThread
    let startMilliseconds = clock.nowMilliseconds()

    let rootPath: String
    do {
      rootPath = try FileTreePolicy.validateLocalAbsolutePath(request.rootPath)
    } catch FileTreePathValidationError.remotePath {
      return unavailable(.remoteUnavailable, request: request, executedOnMainThread: executedOnMainThread)
    } catch {
      return unavailable(.invalidPath, request: request, executedOnMainThread: executedOnMainThread)
    }

    let rootIdentity: FileSearchRootIdentity
    do {
      rootIdentity = try FileSearchRootIdentity(
        workspaceID: request.workspaceID,
        workspaceTabID: request.workspaceTabID,
        rootPath: rootPath,
        sourcePaneContentID: request.sourcePaneContentID,
        rootGeneration: request.rootGeneration,
        indexGeneration: request.indexGeneration,
        contentRevision: request.contentRevision
      )
    } catch {
      return unavailable(.invalidPath, request: request, executedOnMainThread: executedOnMainThread)
    }

    do {
      guard let rootInfo = try fileSystem.fileInfo(at: rootPath) else {
        return unavailable(.missing, rootIdentity: rootIdentity, executedOnMainThread: executedOnMainThread)
      }
      guard rootInfo.kind == .directory || rootInfo.kind == .package else {
        return failure(.notDirectory, rootIdentity: rootIdentity, executedOnMainThread: executedOnMainThread)
      }
      guard rootInfo.isReadable else {
        return failure(.unreadable, rootIdentity: rootIdentity, executedOnMainThread: executedOnMainThread)
      }
      guard !Task.isCancelled else {
        return failure(.staleResult, rootIdentity: rootIdentity, executedOnMainThread: executedOnMainThread)
      }

      let scan = scanRoot(rootIdentity: rootIdentity, budget: request.budget, startedAt: startMilliseconds)
      if let failureReason = scan.rootFailureReason {
        return failure(failureReason, rootIdentity: rootIdentity, executedOnMainThread: executedOnMainThread)
      }
      let summary = FileSearchIndexSummary(
        indexedCount: scan.records.count,
        skippedCount: scan.skippedCount,
        limitedCount: scan.limitedCount,
        maxDepthVisited: scan.maxDepthVisited,
        elapsedMilliseconds: scan.elapsedMilliseconds,
        limitReasons: scan.limitReasons
      )
      let status: FileSearchIndexStatus = scan.limitReasons.isEmpty ? .ready(summary) : .limited(summary)
      let resultState: FileSearchResultState = scan.limitReasons.isEmpty ? .ready : .limited

      return LocalFileSearchIndexResult(
        rootIdentity: rootIdentity,
        records: scan.records,
        status: status,
        summary: summary,
        diagnostics: FileSearchDiagnostics(
          rootIdentity: rootIdentity,
          status: status,
          summary: summary,
          resultState: resultState,
          executedOnMainThread: executedOnMainThread,
          skippedPathCount: scan.skippedCount
        )
      )
    } catch {
      return failure(.failedIndexing, rootIdentity: rootIdentity, executedOnMainThread: executedOnMainThread)
    }
  }

  private func scanRoot(
    rootIdentity: FileSearchRootIdentity,
    budget: FileSearchScannerBudget,
    startedAt startMilliseconds: Int
  ) -> ScanState {
    var state = ScanState(elapsedMilliseconds: 0)
    // Breadth-first: a limited index covers every top-level folder before any folder goes deep.
    let global = fileSystem.readTextFile(at: globalIgnoreFile).map {
      GitIgnoreRuleSet(text: $0, baseDepth: 0)
    }
    let rootIgnore = GitIgnoreStack.containing(
      root: rootIdentity.rootPath, global: global,
      exists: { fileSystem.pathExists($0) }, read: { fileSystem.readTextFile(at: $0) })
    // Resolved once: every symlink found below is compared against it.
    let resolvedRoot = fileSystem.resolvedPath(for: rootIdentity.rootPath)
    var queue = [PendingDirectory(path: rootIdentity.rootPath, depthBelowRoot: 0, ignore: rootIgnore)]
    var nextIndex = 0
    while nextIndex < queue.count, !state.shouldStopTraversal {
      let directory = queue[nextIndex]
      nextIndex += 1
      scanDirectory(
        directory,
        global: global,
        rootIdentity: rootIdentity,
        resolvedRoot: resolvedRoot,
        budget: budget,
        startedAt: startMilliseconds,
        queue: &queue,
        state: &state
      )
    }
    if !state.limitReasons.contains(.elapsedTime) {
      state.elapsedMilliseconds = max(state.elapsedMilliseconds, clock.nowMilliseconds() - startMilliseconds)
    }
    return state
  }

  private func scanDirectory(
    _ directory: PendingDirectory,
    global: GitIgnoreRuleSet?,
    rootIdentity: FileSearchRootIdentity,
    resolvedRoot: String,
    budget: FileSearchScannerBudget,
    startedAt startMilliseconds: Int,
    queue: inout [PendingDirectory],
    state: inout ScanState
  ) {
    let path = directory.path
    let depthBelowRoot = directory.depthBelowRoot
    guard !state.shouldStopTraversal else {
      return
    }
    guard !Task.isCancelled else {
      state.rootFailureReason = .staleResult
      state.shouldStopTraversal = true
      state.records.removeAll()
      return
    }
    guard elapsedWithinBudget(budget, startedAt: startMilliseconds, state: &state) else {
      return
    }

    let ignore = ignoreStack(for: directory, global: global)
    do {
      try fileSystem.visitChildren(at: path) { childName, childKind in
        guard !state.shouldStopTraversal else {
          return false
        }
        guard !Task.isCancelled else {
          state.rootFailureReason = .staleResult
          state.shouldStopTraversal = true
          state.records.removeAll()
          return false
        }
        guard elapsedWithinBudget(budget, startedAt: startMilliseconds, state: &state) else {
          return false
        }

        guard
          !FileTreePolicy.isHiddenDotfile(childName),
          !FileTreePolicy.isStaticNoiseName(childName)
        else {
          state.skippedCount += 1
          return true
        }

        let childDepth = depthBelowRoot + 1
        guard childDepth <= budget.maxDepthBelowRoot else {
          state.limitReasons.insert(.depth)
          state.limitedCount += 1
          state.skippedCount += 1
          return false
        }

        guard state.records.count < budget.maxRecordCount else {
          state.limitReasons.insert(.recordCount)
          state.limitedCount += 1
          state.shouldStopTraversal = true
          return false
        }

        let childPath = path == "/" ? "/" + childName : path + "/" + childName

        // With the entry type from readdir, ignored entries are dropped before any stat. Without
        // it the entry must be stat-ed first to learn whether it is a directory.
        var statted: LocalFileSearchFileInfo?
        if let childKind {
          if let ignore, ignore.isIgnored(childName, isDirectory: childKind == .directory) {
            state.skippedCount += 1
            return true
          }
        } else {
          statted = try? fileSystem.fileInfo(at: childPath)
        }
        // A symlink is the only entry that can lead out of the root: its parent is already inside.
        if childKind == .symbolicLink || statted?.kind == .symlink,
          !isResolved(childPath, containedIn: resolvedRoot)
        {
          state.skippedCount += 1
          return true
        }
        guard let info = statted ?? (try? fileSystem.fileInfo(at: childPath)) else {
          state.skippedCount += 1
          return true
        }

        let isDirectory = info.kind == .directory || info.kind == .package
        guard info.isReadable || !isDirectory else {
          state.skippedCount += 1
          return true
        }
        if childKind == nil, let ignore, ignore.isIgnored(childName, isDirectory: isDirectory) {
          state.skippedCount += 1
          return true
        }

        // The root and every ancestor passed the hidden and noise filter above, as did this name, and
        // the child path is the parent's normalized path plus one plain component.
        let relativePath =
          directory.relativePath.isEmpty ? childName : directory.relativePath + "/" + childName
        state.records.append(
          FileSearchRecord(
            validatedRootPath: rootIdentity.rootPath,
            absolutePath: childPath,
            relativePath: relativePath,
            basename: childName,
            kind: info.kind,
            byteSize: info.kind == .file ? info.byteSize : nil,
            modificationDate: info.modificationDate,
            isHidden: false,
            isStaticNoise: false,
            generation: rootIdentity.indexGeneration
          ))
        state.maxDepthVisited = max(state.maxDepthVisited, childDepth)

        guard isDirectory else {
          return true
        }

        queue.append(
          PendingDirectory(
            path: childPath, relativePath: relativePath, depthBelowRoot: childDepth,
            ignore: ignore?.entering(childName)))
        return true
      }
    } catch {
      guard depthBelowRoot > 0 else {
        state.rootFailureReason = rootFailureReason(for: error)
        state.records.removeAll()
        state.shouldStopTraversal = true
        return
      }
      state.skippedCount += 1
      return
    }
  }

  /// The ignore rules for the children of `directory`: a nested repository starts its own stack,
  /// and only entries inside a repository are ever ignored.
  private func ignoreStack(for directory: PendingDirectory, global: GitIgnoreRuleSet?) -> GitIgnoreStack? {
    var stack = directory.ignore
    let gitMarker = (directory.path as NSString).appendingPathComponent(".git")
    if directory.depthBelowRoot > 0, fileSystem.pathExists(gitMarker) {
      stack = .repository(at: directory.path, global: global, read: { fileSystem.readTextFile(at: $0) })
    }
    let gitignore = (directory.path as NSString).appendingPathComponent(".gitignore")
    return stack?.adding(gitignore: fileSystem.readTextFile(at: gitignore))
  }

  private func rootFailureReason(for error: Error) -> FileSearchFailureReason {
    let nsError = error as NSError
    if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadNoPermissionError {
      return .unreadable
    }
    if nsError.domain == NSPOSIXErrorDomain {
      switch POSIXErrorCode(rawValue: Int32(nsError.code)) {
      case .EACCES, .EPERM:
        return .unreadable
      case .ENOENT:
        return .missing
      case .ENOTDIR:
        return .notDirectory
      default:
        break
      }
    }
    return .failedIndexing
  }

  private func elapsedWithinBudget(
    _ budget: FileSearchScannerBudget,
    startedAt startMilliseconds: Int,
    state: inout ScanState
  ) -> Bool {
    let elapsed = max(0, clock.nowMilliseconds() - startMilliseconds)
    state.elapsedMilliseconds = max(state.elapsedMilliseconds, elapsed)
    guard elapsed <= budget.maxElapsedMilliseconds else {
      state.limitReasons.insert(.elapsedTime)
      state.limitedCount += 1
      state.shouldStopTraversal = true
      return false
    }
    return true
  }

  private func isResolved(_ path: String, containedIn resolvedRoot: String) -> Bool {
    let resolvedPath = fileSystem.resolvedPath(for: path)

    return resolvedRoot == "/"
      || resolvedPath == resolvedRoot
      || resolvedPath.hasPrefix(resolvedRoot + "/")
  }

  private func unavailable(
    _ reason: FileSearchUnavailableReason,
    request: LocalFileSearchIndexRequest,
    executedOnMainThread: Bool
  ) -> LocalFileSearchIndexResult {
    let rootIdentity = fallbackRootIdentity(for: request)
    let summary = FileSearchIndexSummary()
    let status = FileSearchIndexStatus.unavailable(reason)
    return LocalFileSearchIndexResult(
      rootIdentity: nil,
      records: [],
      status: status,
      summary: summary,
      diagnostics: FileSearchDiagnostics(
        rootIdentity: rootIdentity,
        status: status,
        summary: summary,
        resultState: .unavailable,
        executedOnMainThread: executedOnMainThread
      )
    )
  }

  private func unavailable(
    _ reason: FileSearchUnavailableReason,
    rootIdentity: FileSearchRootIdentity,
    executedOnMainThread: Bool
  ) -> LocalFileSearchIndexResult {
    let summary = FileSearchIndexSummary()
    let status = FileSearchIndexStatus.unavailable(reason)
    return LocalFileSearchIndexResult(
      rootIdentity: rootIdentity,
      records: [],
      status: status,
      summary: summary,
      diagnostics: FileSearchDiagnostics(
        rootIdentity: rootIdentity,
        status: status,
        summary: summary,
        resultState: .unavailable,
        executedOnMainThread: executedOnMainThread
      )
    )
  }

  private func failure(
    _ reason: FileSearchFailureReason,
    rootIdentity: FileSearchRootIdentity,
    executedOnMainThread: Bool
  ) -> LocalFileSearchIndexResult {
    let summary = FileSearchIndexSummary()
    let status = FileSearchIndexStatus.failed(reason, nil)
    return LocalFileSearchIndexResult(
      rootIdentity: rootIdentity,
      records: [],
      status: status,
      summary: summary,
      diagnostics: FileSearchDiagnostics(
        rootIdentity: rootIdentity,
        status: status,
        summary: summary,
        resultState: .failed,
        executedOnMainThread: executedOnMainThread
      )
    )
  }

  private func fallbackRootIdentity(for request: LocalFileSearchIndexRequest) -> FileSearchRootIdentity {
    (try? FileSearchRootIdentity(
      workspaceID: request.workspaceID,
      workspaceTabID: request.workspaceTabID,
      rootPath: request.rootPath.hasPrefix("/") ? request.rootPath : "/",
      sourcePaneContentID: request.sourcePaneContentID,
      rootGeneration: request.rootGeneration,
      indexGeneration: request.indexGeneration,
      contentRevision: request.contentRevision
    )) ?? (try! FileSearchRootIdentity(
      workspaceID: request.workspaceID,
      workspaceTabID: request.workspaceTabID,
      rootPath: "/",
      sourcePaneContentID: request.sourcePaneContentID,
      rootGeneration: request.rootGeneration,
      indexGeneration: request.indexGeneration,
      contentRevision: request.contentRevision
    ))
  }
}

private struct PendingDirectory {
  var path: String
  var relativePath = ""
  var depthBelowRoot: Int
  var ignore: GitIgnoreStack?
}

private struct ScanState {
  var records: [FileSearchRecord] = []
  var skippedCount = 0
  var limitedCount = 0
  var maxDepthVisited = 0
  var elapsedMilliseconds: Int
  var limitReasons: Set<FileSearchLimitReason> = []
  var rootFailureReason: FileSearchFailureReason?
  var shouldStopTraversal = false
}

private struct SystemFileSearchClock: LocalFileSearchClock {
  func nowMilliseconds() -> Int {
    Int(ProcessInfo.processInfo.systemUptime * 1_000)
  }
}

private struct FileManagerFileSearchFileSystem: LocalFileSearchFileSystem {
  /// One `lstat` per entry. A symlink counts only when its target exists, as before.
  func fileInfo(at path: String) throws -> LocalFileSearchFileInfo? {
    var status = stat()
    guard lstat(path, &status) == 0 else {
      return nil
    }

    let kind: FileTreeEntryKind
    switch status.st_mode & S_IFMT {
    case S_IFLNK:
      var target = stat()
      guard stat(path, &target) == 0 else {
        return nil
      }
      kind = .symlink
    case S_IFDIR:
      kind = Self.isPackage(path: path) ? .package : .directory
    case S_IFREG:
      kind = .file
    default:
      kind = .unknown
    }

    let modified = status.st_mtimespec
    return LocalFileSearchFileInfo(
      path: path,
      kind: kind,
      byteSize: kind == .file ? Int(status.st_size) : nil,
      modificationDate: Date(
        timeIntervalSince1970: TimeInterval(modified.tv_sec) + TimeInterval(modified.tv_nsec) / 1e9),
      isReadable: access(path, R_OK) == 0
    )
  }

  func visitChildNames(
    at directoryPath: String,
    _ visitor: (_ childName: String) throws -> Bool
  ) throws {
    try visitChildren(at: directoryPath) { name, _ in try visitor(name) }
  }

  func visitChildren(
    at directoryPath: String,
    _ visitor: (_ childName: String, _ kind: LocalFileSearchChildKind?) throws -> Bool
  ) throws {
    guard let directory = opendir(directoryPath) else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    defer {
      closedir(directory)
    }

    while let entry = readdir(directory) {
      let name = withUnsafePointer(to: &entry.pointee.d_name) {
        $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
          String(cString: $0)
        }
      }
      guard name != "." && name != ".." else {
        continue
      }
      let kind: LocalFileSearchChildKind?
      switch Int32(entry.pointee.d_type) {
      case DT_DIR: kind = .directory
      case DT_REG: kind = .file
      case DT_LNK: kind = .symbolicLink
      case DT_UNKNOWN: kind = nil
      default: kind = .other
      }
      guard try visitor(name, kind) else {
        return
      }
    }
  }

  func pathExists(_ path: String) -> Bool {
    var status = stat()
    return lstat(path, &status) == 0
  }

  func readTextFile(at path: String) -> String? {
    let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    var status = stat()
    guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { return nil }
    var bytes = [UInt8](repeating: 0, count: min(Int(status.st_size), 1_048_576))
    let count = read(descriptor, &bytes, bytes.count)
    guard count >= 0 else { return nil }
    return String(decoding: bytes.prefix(count), as: UTF8.self)
  }

  func resolvedPath(for path: String) -> String {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    if realpath(path, &buffer) != nil {
      return String(cString: buffer)
    }
    return URL(fileURLWithPath: path)
      .resolvingSymlinksInPath()
      .standardizedFileURL
      .path
  }

  /// The extension list only: asking LaunchServices through `isPackageKey` costs an IPC per entry.
  private static func isPackage(path: String) -> Bool {
    packageExtensions.contains((path as NSString).pathExtension.lowercased())
  }

  private static let packageExtensions: Set<String> = [
    "app",
    "bundle",
    "framework",
    "playground",
    "xcworkspace",
    "xcodeproj",
  ]
}
