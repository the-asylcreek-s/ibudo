import Foundation
import IbudoCore

public struct ServerFilesWatchSource: LocalFileWatchSource {
  public let service: ServerFilesService
  /// The pause before polling again when changes arrive back to back, as in a build storm.
  let changePacing: Duration
  public init(service: ServerFilesService, changePacing: Duration = .milliseconds(250)) {
    self.service = service
    self.changePacing = changePacing
  }

  public func stream(for scope: LocalFileWatchScope) async -> AsyncStream<LocalFileWatchSourceItem>
  {
    AsyncStream { continuation in
      let task = Task {
        struct Request: Encodable, Sendable {
          let root: String
          let path: String?
          let after: UInt64
        }
        struct Change: Decodable, Sendable {
          let after: UInt64
          let changed: Bool
          let directories: [String]?
          let invalidatedDirectories: [String]?
        }
        var after: UInt64 = 0
        var lastChange: ContinuousClock.Instant?
        var previousOwner: ServerIdentity?
        var reconnectPending = false
        while !Task.isCancelled {
          do {
            // A failed round clears the cached handshake, so a replaced server is seen next round.
            let owner = try await service.identity(reusingVerified: true)
            if let previousOwner, previousOwner != owner {
              after = 0
              reconnectPending = true
            }
            previousOwner = owner
            let change = try await service.client.execute(
              method: "files.watch",
              payload: Request(
                root: scope.watchRootPath,
                path: {
                  if case .previewPane(let preview) = scope { return preview.watchedFilePath }
                  return nil
                }(), after: after), identity: owner,
              timeout: 30, returning: Change.self
            ).value
            let isPreviewScope: Bool
            if case .previewPane = scope { isPreviewScope = true } else { isPreviewScope = false }
            if after != 0, change.changed, case .treeRoot = scope,
              let directories = change.directories
            {
              let root = scope.watchRootPath
              let prefix = root == "/" ? root : root + "/"
              let absolutePath: (String) -> String = { $0 == "." ? root : prefix + $0 }
              continuation.yield(
                .rawEvent(
                  scope: scope, kind: .directoryChanges,
                  changedPaths: directories.map(absolutePath),
                  invalidatedDirectories: (change.invalidatedDirectories ?? []).map(absolutePath)))
            } else if change.changed || (after == 0 && (!isPreviewScope || reconnectPending)) {
              let path: String
              switch scope {
              case .treeRoot: path = scope.watchRootPath
              case .previewPane(let preview): path = preview.watchedFilePath
              }
              continuation.yield(.rawEvent(scope: scope, kind: .rescan, changedPaths: [path]))
            }
            reconnectPending = false
            after = change.after
            if change.changed, !isPreviewScope {
              // Back-to-back tree changes are a storm: take them in a few batches, not one poll
              // per flush. A preview watches one file and reloads at once.
              if let lastChange, ContinuousClock.now - lastChange < changePacing {
                try? await Task.sleep(for: changePacing)
              }
              lastChange = .now
            }
          } catch {
            guard !Task.isCancelled else { break }
            continuation.yield(
              .failure(
                LocalFileWatchFailure(
                  scope: scope, reason: .unavailable,
                  diagnosticCode: "file_watch.server_unavailable",
                  message: "Files server is unavailable.")))
            // Keep the subscription alive across an explicit server replacement.
            after = 0
            reconnectPending = true
            try? await Task.sleep(for: .seconds(2))
          }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}
