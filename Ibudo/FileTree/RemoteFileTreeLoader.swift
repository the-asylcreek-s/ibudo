import Foundation
import IbudoCore
import IbudoServices

@MainActor
enum RemoteFileTreeLoader {
  static func list(
    target: TerminalContextTarget,
    request: LocalFileTreeListRequest,
    read: (TerminalContextTarget, SSHRemoteFilesRequest) async throws -> SSHRemoteFilesResponse
  ) async -> LocalFileTreeListResult {
    guard let identity = request.identity else { return unavailable(request) }
    do {
      let operation = try SSHRemoteFilesRequest(
        method: .list, root: request.rootPath, path: request.directoryPath)
      let entries: [SSHRemoteFileEntry]
      var truncatedTotal: Int?
      switch try await read(target, operation) {
      case .list(let listed, _):
        entries = listed
      case .truncatedList(let listed, let total):
        entries = listed
        truncatedTotal = total
      default:
        return result(request, state: .failed(.failedListing, identity))
      }
      let rows = try entries.map { entry in
        let path = request.directoryPath == "/"
          ? "/" + entry.name : request.directoryPath + "/" + entry.name
        return try FileTreeEntry(
          rootPath: request.rootPath, absolutePath: path,
          kind: kind(entry.kind), byteSize: Int(clamping: entry.size),
          modificationDate: entry.modified.map(Date.init(timeIntervalSince1970:)))
      }
      let prepared = FileTreePolicy.prepareListing(
        entries: rows, filters: request.filters, limit: SSHRemoteFilesLimits.maximumEntries)
      return result(
        request,
        state: .loaded(
          FileTreeDirectoryListing(
            entries: prepared.entries, isLimited: truncatedTotal != nil,
            totalEntryCount: truncatedTotal ?? entries.count,
            rowLimit: SSHRemoteFilesLimits.maximumEntries),
          identity))
    } catch let error as SSHRemoteFilesError {
      let state: FileTreeDirectoryState
      switch error {
      case .unavailable, .staleContext, .cancelled:
        state = .unavailable(.remoteUnavailable)
      case .readFailure(.notFound): state = .failed(.missing, identity)
      case .readFailure(.permissionDenied): state = .failed(.unreadable, identity)
      case .readFailure(.notDirectory): state = .failed(.notDirectory, identity)
      case .readFailure(.invalidPath): state = .failed(.outsideRoot, identity)
      default: state = .failed(.failedListing, identity)
      }
      return result(request, state: state)
    } catch {
      return result(request, state: .failed(.failedListing, identity))
    }
  }

  static func unavailable(_ request: LocalFileTreeListRequest) -> LocalFileTreeListResult {
    result(request, state: .unavailable(.remoteUnavailable))
  }

  private static func result(
    _ request: LocalFileTreeListRequest, state: FileTreeDirectoryState
  ) -> LocalFileTreeListResult {
    let redacted = LocalFileTreeListRequest(
      workspaceID: "remote", workspaceTabID: "remote", panelMode: .files,
      rootPath: "/", directoryPath: "/", sourcePaneContentID: "remote",
      contextGeneration: .initial, requestID: "remote")
    return LocalFileTreeListResult(
      identity: request.identity, state: state,
      diagnostics: LocalFileTreeDiagnostics(
        request: redacted, returnedRowCount: 0, totalEntryCount: 0,
        rowLimit: SSHRemoteFilesLimits.maximumEntries, isLimited: false,
        resultState: .unavailable, executedOnMainThread: false))
  }

  private static func kind(_ kind: SSHRemoteFileKind) -> FileTreeEntryKind {
    switch kind {
    case .directory: .directory
    case .file: .file
    case .symlink: .symlink
    case .other: .unknown
    }
  }
}
