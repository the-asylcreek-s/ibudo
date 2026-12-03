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

public protocol LocalFileSearchFileSystem: Sendable {
  func fileInfo(at path: String) throws -> LocalFileSearchFileInfo?
  func visitChildNames(
    at directoryPath: String,
    _ visitor: (_ childName: String) throws -> Bool
  ) throws
  func resolvedPath(for path: String) -> String
}

public protocol LocalFileSearchClock: Sendable {
  func nowMilliseconds() -> Int
}

public final class LocalFileSearchIndexService: @unchecked Sendable {
  private let fileSystem: LocalFileSearchFileSystem
  private let clock: LocalFileSearchClock

  public init(fileSystem: LocalFileSearchFileSystem? = nil, clock: LocalFileSearchClock? = nil) {
    self.fileSystem = fileSystem ?? FileManagerFileSearchFileSystem()
    self.clock = clock ?? SystemFileSearchClock()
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
      guard isResolvedPath(rootPath, containedIn: rootPath) else {
        return failure(.outsideRoot, rootIdentity: rootIdentity, executedOnMainThread: executedOnMainThread)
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
    var queue = [(path: rootIdentity.rootPath, depthBelowRoot: 0)]
    var nextIndex = 0
    while nextIndex < queue.count, !state.shouldStopTraversal {
      let directory = queue[nextIndex]
      nextIndex += 1
      scanDirectory(
        path: directory.path,
        depthBelowRoot: directory.depthBelowRoot,
        rootIdentity: rootIdentity,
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
    path: String,
    depthBelowRoot: Int,
    rootIdentity: FileSearchRootIdentity,
    budget: FileSearchScannerBudget,
    startedAt startMilliseconds: Int,
    queue: inout [(path: String, depthBelowRoot: Int)],
    state: inout ScanState
  ) {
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

    do {
      try fileSystem.visitChildNames(at: path) { childName in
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

        let childPath = URL(fileURLWithPath: path, isDirectory: true)
          .appendingPathComponent(childName)
          .path

        guard
          (try? FileTreePolicy.isLexicallyContained(path: childPath, root: rootIdentity.rootPath)) == true,
          isResolvedPath(childPath, containedIn: rootIdentity.rootPath),
          let info = try? fileSystem.fileInfo(at: childPath)
        else {
          state.skippedCount += 1
          return true
        }

        guard info.isReadable || !(info.kind == .directory || info.kind == .package) else {
          state.skippedCount += 1
          return true
        }

        if let record = try? FileSearchRecord(
          rootPath: rootIdentity.rootPath,
          absolutePath: info.path,
          kind: info.kind,
          byteSize: info.kind == .file ? info.byteSize : nil,
          modificationDate: info.modificationDate,
          generation: rootIdentity.indexGeneration
        ) {
          state.records.append(record)
          state.maxDepthVisited = max(state.maxDepthVisited, childDepth)
        } else {
          state.skippedCount += 1
          return true
        }

        guard info.kind == .directory || info.kind == .package else {
          return true
        }

        queue.append((path: info.path, depthBelowRoot: childDepth))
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

  private func isResolvedPath(_ path: String, containedIn rootPath: String) -> Bool {
    let resolvedPath = fileSystem.resolvedPath(for: path)
    let resolvedRoot = fileSystem.resolvedPath(for: rootPath)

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
  func fileInfo(at path: String) throws -> LocalFileSearchFileInfo? {
    var isDirectory = ObjCBool(false)
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
      return nil
    }

    let url = URL(fileURLWithPath: path)
    let values = try? url.resourceValues(forKeys: [
      .contentModificationDateKey,
      .fileSizeKey,
      .isDirectoryKey,
      .isPackageKey,
      .isRegularFileKey,
      .isSymbolicLinkKey,
    ])

    let kind = entryKind(url: url, values: values, isDirectory: isDirectory.boolValue)
    return LocalFileSearchFileInfo(
      path: path,
      kind: kind,
      byteSize: values?.isRegularFile == true ? values?.fileSize : nil,
      modificationDate: values?.contentModificationDate,
      isReadable: FileManager.default.isReadableFile(atPath: path)
    )
  }

  func visitChildNames(
    at directoryPath: String,
    _ visitor: (_ childName: String) throws -> Bool
  ) throws {
    guard let directory = opendir(directoryPath) else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    defer {
      closedir(directory)
    }

    while let entry = readdir(directory) {
      var directoryEntry = entry.pointee
      let name = withUnsafePointer(to: &directoryEntry.d_name.0) {
        String(cString: $0)
      }
      guard name != "." && name != ".." else {
        continue
      }
      guard try visitor(name) else {
        return
      }
    }
  }

  func resolvedPath(for path: String) -> String {
    URL(fileURLWithPath: path)
      .resolvingSymlinksInPath()
      .standardizedFileURL
      .path
  }

  private func entryKind(
    url: URL,
    values: URLResourceValues?,
    isDirectory: Bool
  ) -> FileTreeEntryKind {
    if values?.isSymbolicLink == true {
      return .symlink
    }
    if values?.isDirectory == true || isDirectory {
      return isPackage(url: url, values: values) ? .package : .directory
    }
    if values?.isRegularFile == true {
      return .file
    }
    return .unknown
  }

  private func isPackage(url: URL, values: URLResourceValues?) -> Bool {
    if values?.isPackage == true {
      return true
    }
    return Self.packageExtensions.contains(url.pathExtension.lowercased())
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
