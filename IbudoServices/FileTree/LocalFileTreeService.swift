import Darwin
import Foundation
import IbudoCore

public struct LocalFileTreeListRequest: Sendable, Equatable {
  private let payload: Payload
  public var filters: FileTreeFilters

  public init(identity: FileTreeRequestIdentity, filters: FileTreeFilters = FileTreeFilters()) {
    self.payload = .validated(identity)
    self.filters = filters
  }

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    panelMode: PanelModeID,
    rootPath: String,
    directoryPath: String,
    sourcePaneContentID: PaneContentID,
    contextGeneration: FileTreeContextGeneration,
    requestID: FileTreeRequestID,
    filters: FileTreeFilters = FileTreeFilters()
  ) {
    self.payload = .raw(
      RawPayload(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        panelMode: panelMode,
        rootPath: rootPath,
        directoryPath: directoryPath,
        sourcePaneContentID: sourcePaneContentID,
        contextGeneration: contextGeneration,
        requestID: requestID
      )
    )
    self.filters = filters
  }

  public var identity: FileTreeRequestIdentity? {
    guard case .validated(let identity) = payload else {
      return nil
    }
    return identity
  }

  public var workspaceID: WorkspaceID { rawPayload.workspaceID }
  public var workspaceTabID: WorkspaceTabID { rawPayload.workspaceTabID }
  public var panelMode: PanelModeID { rawPayload.panelMode }
  public var rootPath: String { rawPayload.rootPath }
  public var directoryPath: String { rawPayload.directoryPath }
  public var sourcePaneContentID: PaneContentID { rawPayload.sourcePaneContentID }
  public var contextGeneration: FileTreeContextGeneration { rawPayload.contextGeneration }
  public var requestID: FileTreeRequestID { rawPayload.requestID }

  private var rawPayload: RawPayload {
    switch payload {
    case .validated(let identity):
      RawPayload(
        workspaceID: identity.workspaceID,
        workspaceTabID: identity.workspaceTabID,
        panelMode: identity.panelMode,
        rootPath: identity.rootPath,
        directoryPath: identity.directoryPath,
        sourcePaneContentID: identity.sourcePaneContentID,
        contextGeneration: identity.contextGeneration,
        requestID: identity.requestID
      )
    case .raw(let rawPayload):
      rawPayload
    }
  }

  private enum Payload: Sendable, Equatable {
    case validated(FileTreeRequestIdentity)
    case raw(RawPayload)
  }

  private struct RawPayload: Sendable, Equatable {
    var workspaceID: WorkspaceID
    var workspaceTabID: WorkspaceTabID
    var panelMode: PanelModeID
    var rootPath: String
    var directoryPath: String
    var sourcePaneContentID: PaneContentID
    var contextGeneration: FileTreeContextGeneration
    var requestID: FileTreeRequestID
  }
}

public struct LocalFileTreeListResult: Sendable, Equatable {
  public var identity: FileTreeRequestIdentity?
  public var state: FileTreeDirectoryState
  public var diagnostics: LocalFileTreeDiagnostics

  public init(
    identity: FileTreeRequestIdentity?,
    state: FileTreeDirectoryState,
    diagnostics: LocalFileTreeDiagnostics
  ) {
    self.identity = identity
    self.state = state
    self.diagnostics = diagnostics
  }
}

struct LocalFileTreeDirectoryEntryRead: Sendable {
  var names: [String]
  var reachedLimit: Bool
}

typealias LocalFileTreeDirectoryEntryReader = @Sendable (
  _ path: String,
  _ maxRawEntryCount: Int
) throws -> LocalFileTreeDirectoryEntryRead

public final class LocalFileTreeService: @unchecked Sendable {
  private let fileManager: FileManager
  private let directoryEntryReader: LocalFileTreeDirectoryEntryReader

  public init(fileManager: FileManager = .default) {
    self.fileManager = fileManager
    self.directoryEntryReader = { path, maxRawEntryCount in
      try Self.readDirectoryEntryNames(at: path, maxRawEntryCount: maxRawEntryCount)
    }
  }

  init(
    fileManager: FileManager = .default,
    directoryEntryReader: @escaping LocalFileTreeDirectoryEntryReader
  ) {
    self.fileManager = fileManager
    self.directoryEntryReader = directoryEntryReader
  }

  public func list(_ request: LocalFileTreeListRequest) async -> LocalFileTreeListResult {
    let task = Task.detached(priority: .utility) {
      self.listSynchronously(request)
    }
    return await task.value
  }

  private func listSynchronously(_ request: LocalFileTreeListRequest) -> LocalFileTreeListResult {
    let executedOnMainThread = Thread.isMainThread

    let rootPath: String
    let directoryPath: String

    switch validatedPath(request.rootPath) {
    case .valid(let validatedRootPath):
      rootPath = validatedRootPath
    case .invalid(let reason):
      return unavailable(reason, request: request, identity: nil, executedOnMainThread: executedOnMainThread)
    }

    switch validatedPath(request.directoryPath) {
    case .valid(let validatedDirectoryPath):
      directoryPath = validatedDirectoryPath
    case .invalid(let reason):
      return unavailable(reason, request: request, identity: nil, executedOnMainThread: executedOnMainThread)
    }

    guard (try? FileTreePolicy.isLexicallyContained(path: directoryPath, root: rootPath)) == true else {
      return unavailable(.outsideRoot, request: request, identity: nil, executedOnMainThread: executedOnMainThread)
    }

    let identity: FileTreeRequestIdentity
    do {
      identity = try FileTreeRequestIdentity(
        workspaceID: request.workspaceID,
        workspaceTabID: request.workspaceTabID,
        panelMode: request.panelMode,
        rootPath: rootPath,
        directoryPath: directoryPath,
        sourcePaneContentID: request.sourcePaneContentID,
        contextGeneration: request.contextGeneration,
        requestID: request.requestID
      )
    } catch {
      return unavailable(.invalidPath, request: request, identity: nil, executedOnMainThread: executedOnMainThread)
    }

    do {
      if let unavailableReason = unavailableReasonForDirectory(path: rootPath) {
        return unavailable(
          unavailableReason,
          request: request,
          identity: identity,
          executedOnMainThread: executedOnMainThread
        )
      }

      if let unavailableReason = unavailableReasonForDirectory(path: directoryPath) {
        return unavailable(
          unavailableReason,
          request: request,
          identity: identity,
          executedOnMainThread: executedOnMainThread
        )
      }

      guard resolvedPath(directoryPath, isContainedIn: rootPath) else {
        return unavailable(
          .outsideRoot,
          request: request,
          identity: identity,
          executedOnMainThread: executedOnMainThread
        )
      }

      let boundedEntries = try boundedDirectoryEntries(
        at: directoryPath,
        rootPath: rootPath,
        directoryPath: directoryPath,
        limit: FileTreePolicy.defaultRowLimit,
        filters: request.filters
      )
      let preparedListing = FileTreePolicy.prepareListing(entries: boundedEntries.entries, filters: request.filters)
      let listing = FileTreeDirectoryListing(
        entries: preparedListing.entries,
        isLimited: preparedListing.isLimited || boundedEntries.isLimited,
        totalEntryCount: max(preparedListing.totalEntryCount, boundedEntries.reportedTotalEntryCount),
        rowLimit: preparedListing.rowLimit
      )

      return LocalFileTreeListResult(
        identity: identity,
        state: .loaded(listing, identity),
        diagnostics: LocalFileTreeDiagnostics(
          request: request,
          returnedRowCount: listing.entries.count,
          totalEntryCount: listing.totalEntryCount,
          rowLimit: listing.rowLimit,
          isLimited: listing.isLimited,
          resultState: .loaded,
          executedOnMainThread: executedOnMainThread
        )
      )
    } catch let error as NSError {
      return result(for: error, request: request, identity: identity, executedOnMainThread: executedOnMainThread)
    } catch {
      return failed(.failedListing, request: request, identity: identity, executedOnMainThread: executedOnMainThread)
    }
  }

  private func validatedPath(_ path: String) -> PathValidationResult {
    do {
      return .valid(try FileTreePolicy.validateLocalAbsolutePath(path))
    } catch FileTreePathValidationError.remotePath {
      return .invalid(.remoteUnavailable)
    } catch {
      return .invalid(.invalidPath)
    }
  }

  private func boundedDirectoryEntries(
    at path: String,
    rootPath: String,
    directoryPath: String,
    limit: Int,
    filters: FileTreeFilters
  ) throws -> BoundedDirectoryEntries {
    let normalizedLimit = max(0, limit)
    let rawScanLimit = max(normalizedLimit + 1, normalizedLimit * Self.rawEntryScanMultiplier + 1)
    let rawRead = try directoryEntryReader(path, rawScanLimit)
    let visibleNames = rawRead.names.filter { isVisibleEntryName($0, filters: filters) }
    let entries = visibleNames.compactMap { entryName in
      try? entry(forName: entryName, rootPath: rootPath, directoryPath: directoryPath)
    }

    return BoundedDirectoryEntries(
      entries: entries,
      isLimited: rawRead.reachedLimit || visibleNames.count > normalizedLimit,
      reportedTotalEntryCount: rawRead.reachedLimit
        ? max(visibleNames.count, normalizedLimit + 1)
        : visibleNames.count
    )
  }

  private static func readDirectoryEntryNames(
    at path: String,
    maxRawEntryCount: Int
  ) throws -> LocalFileTreeDirectoryEntryRead {
    let normalizedLimit = max(0, maxRawEntryCount)
    guard normalizedLimit > 0 else {
      return LocalFileTreeDirectoryEntryRead(names: [], reachedLimit: true)
    }
    guard let directory = opendir(path) else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    defer {
      closedir(directory)
    }

    var names: [String] = []
    while let entry = readdir(directory) {
      var directoryEntry = entry.pointee
      let name = withUnsafePointer(to: &directoryEntry.d_name.0) {
        String(cString: $0)
      }
      guard name != "." && name != ".." else {
        continue
      }
      names.append(name)
      if names.count >= normalizedLimit {
        return LocalFileTreeDirectoryEntryRead(
          names: names,
          reachedLimit: true
        )
      }
    }

    return LocalFileTreeDirectoryEntryRead(
      names: names,
      reachedLimit: false
    )
  }

  private func isVisibleEntryName(_ name: String, filters: FileTreeFilters) -> Bool {
    (filters.showHiddenDotfiles || !FileTreePolicy.isHiddenDotfile(name))
      && (filters.showStaticNoise || !FileTreePolicy.isStaticNoiseName(name))
  }

  private func unavailableReasonForDirectory(path: String) -> FileTreeUnavailableReason? {
    var isDirectory = ObjCBool(false)
    guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else {
      return .missing
    }
    guard isDirectory.boolValue else {
      return .notDirectory
    }
    guard fileManager.isReadableFile(atPath: path) else {
      return .unreadable
    }
    return nil
  }

  private func resolvedPath(_ path: String, isContainedIn rootPath: String) -> Bool {
    let resolvedPath = URL(fileURLWithPath: path)
      .resolvingSymlinksInPath()
      .standardizedFileURL
      .path
    let resolvedRoot = URL(fileURLWithPath: rootPath)
      .resolvingSymlinksInPath()
      .standardizedFileURL
      .path

    return resolvedRoot == "/"
      || resolvedPath == resolvedRoot
      || resolvedPath.hasPrefix(resolvedRoot + "/")
  }

  private func entry(forName name: String, rootPath: String, directoryPath: String) throws -> FileTreeEntry {
    let url = URL(fileURLWithPath: directoryPath, isDirectory: true)
      .appendingPathComponent(name)
    let absolutePath = URL(fileURLWithPath: directoryPath)
      .appendingPathComponent(name)
      .path

    guard
      let values = try? url.resourceValues(forKeys: [
        .contentModificationDateKey,
        .fileSizeKey,
        .isDirectoryKey,
        .isPackageKey,
        .isRegularFileKey,
        .isSymbolicLinkKey,
      ])
    else {
      return try FileTreeEntry(rootPath: rootPath, absolutePath: absolutePath, kind: .unknown)
    }

    return try FileTreeEntry(
      rootPath: rootPath,
      absolutePath: absolutePath,
      kind: entryKind(url: url, values: values),
      byteSize: values.isRegularFile == true ? values.fileSize : nil,
      modificationDate: values.contentModificationDate
    )
  }

  private func entryKind(url: URL, values: URLResourceValues) -> FileTreeEntryKind {
    if values.isSymbolicLink == true {
      return .symlink
    }
    if values.isDirectory == true {
      return isPackage(url: url, values: values) ? .package : .directory
    }
    if values.isRegularFile == true {
      return .file
    }
    return .unknown
  }

  private func isPackage(url: URL, values: URLResourceValues) -> Bool {
    if values.isPackage == true {
      return true
    }
    return Self.packageExtensions.contains(url.pathExtension.lowercased())
  }

  private func result(
    for error: NSError,
    request: LocalFileTreeListRequest,
    identity: FileTreeRequestIdentity,
    executedOnMainThread: Bool
  ) -> LocalFileTreeListResult {
    if error.domain == NSCocoaErrorDomain {
      switch error.code {
      case NSFileNoSuchFileError:
        return unavailable(.missing, request: request, identity: identity, executedOnMainThread: executedOnMainThread)
      case NSFileReadNoPermissionError:
        return unavailable(.unreadable, request: request, identity: identity, executedOnMainThread: executedOnMainThread)
      default:
        break
      }
    }

    if error.domain == NSPOSIXErrorDomain {
      switch POSIXErrorCode(rawValue: Int32(error.code)) {
      case .ENOENT:
        return unavailable(.missing, request: request, identity: identity, executedOnMainThread: executedOnMainThread)
      case .EACCES, .EPERM:
        return unavailable(.unreadable, request: request, identity: identity, executedOnMainThread: executedOnMainThread)
      case .ENOTDIR:
        return unavailable(.notDirectory, request: request, identity: identity, executedOnMainThread: executedOnMainThread)
      default:
        break
      }
    }

    return failed(.failedListing, request: request, identity: identity, executedOnMainThread: executedOnMainThread)
  }

  private func unavailable(
    _ reason: FileTreeUnavailableReason,
    request: LocalFileTreeListRequest,
    identity: FileTreeRequestIdentity?,
    executedOnMainThread: Bool
  ) -> LocalFileTreeListResult {
    LocalFileTreeListResult(
      identity: identity,
      state: .unavailable(reason),
      diagnostics: LocalFileTreeDiagnostics(
        request: request,
        returnedRowCount: 0,
        totalEntryCount: 0,
        rowLimit: FileTreePolicy.defaultRowLimit,
        isLimited: false,
        resultState: .unavailable,
        executedOnMainThread: executedOnMainThread
      )
    )
  }

  private func failed(
    _ reason: FileTreeFailureReason,
    request: LocalFileTreeListRequest,
    identity: FileTreeRequestIdentity,
    executedOnMainThread: Bool
  ) -> LocalFileTreeListResult {
    LocalFileTreeListResult(
      identity: identity,
      state: .failed(reason, identity),
      diagnostics: LocalFileTreeDiagnostics(
        request: request,
        returnedRowCount: 0,
        totalEntryCount: 0,
        rowLimit: FileTreePolicy.defaultRowLimit,
        isLimited: false,
        resultState: .failed,
        executedOnMainThread: executedOnMainThread
      )
    )
  }

  private static let packageExtensions: Set<String> = [
    "app",
    "bundle",
    "framework",
    "playground",
    "xcworkspace",
    "xcodeproj",
  ]
  private static let rawEntryScanMultiplier = 16
}

private enum PathValidationResult {
  case valid(String)
  case invalid(FileTreeUnavailableReason)
}

private struct BoundedDirectoryEntries {
  var entries: [FileTreeEntry]
  var isLimited: Bool
  var reportedTotalEntryCount: Int
}
