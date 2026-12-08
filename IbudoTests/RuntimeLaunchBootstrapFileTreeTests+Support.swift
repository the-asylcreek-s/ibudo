import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import Observation
import Synchronization
import XCTest

@testable import IbudoAppShell

final class FileTreePublicationProbe: Sendable {
  private let count = Mutex(0)

  @MainActor
  init(_ read: () -> Void) {
    withObservationTracking(read, onChange: { [self] in count.withLock { $0 += 1 } })
  }

  var invalidations: Int { count.withLock { $0 } }
}

extension RuntimeLaunchBootstrapFileTreeTests {
  nonisolated func localProvider(workingDirectory: String) -> NvimTerminalContextProviderSnapshot {
    NvimTerminalContextProviderSnapshot(
      status: .available,
      workingDirectory: workingDirectory,
      instanceID: UUID().uuidString,
      lastSeenAt: Date(),
      staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970
    )
  }
}

func loadedState(
  for request: LocalFileTreeListRequest,
  childName: String,
  kind: FileTreeEntryKind = .file
) -> FileTreeDirectoryState {
  let entry = try! FileTreeEntry(
    rootPath: request.rootPath,
    absolutePath: URL(fileURLWithPath: request.rootPath).appendingPathComponent(childName).path,
    kind: kind
  )
  let identity = try! FileTreeRequestIdentity(
    workspaceID: request.workspaceID,
    workspaceTabID: request.workspaceTabID,
    panelMode: request.panelMode,
    rootPath: request.rootPath,
    directoryPath: request.directoryPath,
    sourcePaneContentID: request.sourcePaneContentID,
    contextGeneration: request.contextGeneration,
    requestID: request.requestID
  )
  return .loaded(
    FileTreeDirectoryListing(entries: [entry], isLimited: false, totalEntryCount: 1), identity)
}

func loadedState(
  for request: LocalFileTreeListRequest,
  entries: [FileTreeEntry]
) -> FileTreeDirectoryState {
  let identity = try! FileTreeRequestIdentity(
    workspaceID: request.workspaceID,
    workspaceTabID: request.workspaceTabID,
    panelMode: request.panelMode,
    rootPath: request.rootPath,
    directoryPath: request.directoryPath,
    sourcePaneContentID: request.sourcePaneContentID,
    contextGeneration: request.contextGeneration,
    requestID: request.requestID
  )
  return .loaded(
    FileTreeDirectoryListing(entries: entries, isLimited: false, totalEntryCount: entries.count),
    identity
  )
}

@MainActor
func fileTreeRuntimeModel(
  rootPath: String,
  loader: SuspendedFileTreeLoader
) -> FileTreeRuntimeModel {
  let model = FileTreeRuntimeModel(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    loader: { request in await loader.load(request) },
    traceRecorder: nil
  )
  model.retarget(
    FileTreeRuntimeTarget(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1",
      sourcePaneTitle: nil,
      sourcePaneIndex: nil,
      rootPath: rootPath,
      providerGeneration: 1
    )
  )
  return model
}

func loadedEntryNames(in state: FileTreeDirectoryState?) -> [String]? {
  guard case .loaded(let listing, _) = state else {
    return nil
  }
  return listing.entries.map(\.name)
}

actor RecordingFileTreeLoader {
  private var requests: [LocalFileTreeListRequest] = []
  private let childKind: FileTreeEntryKind

  init(childKind: FileTreeEntryKind = .file) {
    self.childKind = childKind
  }

  func load(_ request: LocalFileTreeListRequest) async -> LocalFileTreeListResult {
    requests.append(request)
    return LocalFileTreeListResult(
      identity: request.identity,
      state: loadedState(for: request, childName: "root.txt", kind: childKind),
      diagnostics: diagnostics(for: request, state: .loaded)
    )
  }

  func rootPaths() -> [String] {
    requests.map(\.rootPath)
  }

  func directoryPaths() -> [String] {
    requests.map(\.directoryPath)
  }
}

final class RecordingPasteboard: @unchecked Sendable {
  private(set) var values: [String] = []

  func copy(_ value: String) -> Bool {
    values.append(value)
    return true
  }
}

actor SuspendedFileTreeLoader {
  private struct Pending {
    var request: LocalFileTreeListRequest
    var continuation: CheckedContinuation<LocalFileTreeListResult, Never>
  }

  private var pending: [Pending] = []

  func load(_ request: LocalFileTreeListRequest) async -> LocalFileTreeListResult {
    await withCheckedContinuation { continuation in
      pending.append(Pending(request: request, continuation: continuation))
    }
  }

  func waitForRequest(rootPath: String) async -> LocalFileTreeListRequest? {
    for _ in 0..<100 {
      if let request = pending.first(where: { $0.request.rootPath == rootPath })?.request {
        return request
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return nil
  }

  func waitForRequest(
    directoryPath: String,
    excluding requestID: FileTreeRequestID? = nil,
    attempts: Int = 100
  ) async -> LocalFileTreeListRequest? {
    for _ in 0..<attempts {
      if let request = pending.first(where: {
        $0.request.directoryPath == directoryPath && $0.request.requestID != requestID
      })?.request {
        return request
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return nil
  }

  func pendingRequest(
    directoryPath: String,
    excluding requestID: FileTreeRequestID? = nil
  ) -> LocalFileTreeListRequest? {
    pending.first(where: {
      $0.request.directoryPath == directoryPath && $0.request.requestID != requestID
    })?.request
  }

  func finish(_ request: LocalFileTreeListRequest, state: FileTreeDirectoryState) {
    guard let index = pending.firstIndex(where: { $0.request == request }) else {
      return
    }
    let pendingRequest = pending.remove(at: index)
    pendingRequest.continuation.resume(
      returning: LocalFileTreeListResult(
        identity: request.identity,
        state: state,
        diagnostics: diagnostics(for: request, state: .loaded)
      )
    )
  }

  func awaitTaskCompletingWithoutRequest<T: Sendable>(
    _ task: Task<T, Never>,
    directoryPath: String,
    excluding requestID: FileTreeRequestID? = nil,
    stateForUnexpected: @escaping @Sendable (LocalFileTreeListRequest) -> FileTreeDirectoryState
  ) async -> LocalFileTreeListRequest? {
    let monitor = Task<LocalFileTreeListRequest?, Never> {
      var firstUnexpected: LocalFileTreeListRequest?
      while !Task.isCancelled {
        if let unexpected = await self.pendingRequest(
          directoryPath: directoryPath, excluding: requestID)
        {
          if firstUnexpected == nil { firstUnexpected = unexpected }
          await self.finish(unexpected, state: stateForUnexpected(unexpected))
          continue
        }
        try? await Task.sleep(nanoseconds: 5_000_000)
      }
      return firstUnexpected
    }
    _ = await task.value
    monitor.cancel()
    return await monitor.value
  }
}

func diagnostics(
  for request: LocalFileTreeListRequest,
  state: LocalFileTreeResultState
) -> LocalFileTreeDiagnostics {
  LocalFileTreeDiagnostics(
    request: request,
    returnedRowCount: 1,
    totalEntryCount: 1,
    rowLimit: FileTreePolicy.defaultRowLimit,
    isLimited: false,
    resultState: state,
    executedOnMainThread: false
  )
}

func fileTreeWaitUntil(
  _ predicate: @escaping @MainActor () -> Bool
) async -> Bool {
  for _ in 0..<50 {
    if await predicate() {
      return true
    }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return await predicate()
}

func waitForDirectoryPaths(
  _ loader: RecordingFileTreeLoader,
  count: Int
) async -> [String] {
  for _ in 0..<50 {
    let paths = await loader.directoryPaths()
    if paths.count >= count {
      return paths
    }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return await loader.directoryPaths()
}

@MainActor
func waitForFileSearchSnapshot(
  runtime: IbudoRuntime,
  tabID: WorkspaceTabID
) async -> FileSearchRuntimeSnapshot? {
  runtime.fileSearchRuntimeStore.requestIndex(tabID: tabID)  // the app indexes only searched roots
  for _ in 0..<100 {
    if let snapshot = runtime.fileSearchRuntimeStore.currentRootSnapshot(for: tabID),
      !snapshot.records.isEmpty
    {
      return snapshot
    }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return runtime.fileSearchRuntimeStore.currentRootSnapshot(for: tabID)
}

@MainActor
func waitForFileSearchQuerySnapshot(
  runtime: IbudoRuntime,
  tabID: WorkspaceTabID,
  query: String,
  includeHidden: Bool = false,
  includeStaticNoise: Bool = false
) async -> FileSearchRuntimeSnapshot? {
  for _ in 0..<100 {
    if let snapshot = runtime.fileSearchRuntimeStore.currentRootSnapshot(for: tabID),
      snapshot.query.rawText == query,
      snapshot.query.includeHidden == includeHidden,
      snapshot.query.includeStaticNoise == includeStaticNoise,
      !runtime.fileSearchRuntimeStore.hasActivePresentationWork(for: tabID)
    {
      return snapshot
    }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return runtime.fileSearchRuntimeStore.currentRootSnapshot(for: tabID)
}

@MainActor
extension FilesRuntimeServices {
  static var localFixture: Self {
    Self(
      preview: { await LocalFilePreviewService().load($0) },
      tree: { await LocalFileTreeService().list($0) },
      index: { await LocalFileSearchIndexService().rebuild($0) },
      watch: { await LocalFileWatchService().startWatching($0) }, server: nil)
  }
}

extension FilesRuntimeServices {
  /// The services production assembles: the tree reads through the owner's server.
  static func serverBackedFixture(server: ServerFilesService) -> Self {
    Self(
      preview: { await LocalFilePreviewService().load($0) },
      tree: { await LocalFileTreeService().list($0) },
      index: { await LocalFileSearchIndexService().rebuild($0) },
      watch: { await LocalFileWatchService().startWatching($0) }, server: server)
  }
}
