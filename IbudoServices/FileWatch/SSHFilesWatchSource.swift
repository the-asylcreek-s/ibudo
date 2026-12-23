import Foundation
import IbudoCore

/// Follows a folder on an SSH host with the helper's long poll (`ssh.files.watch`), as
/// `ServerFilesWatchSource` follows a local one: the same events, the same pacing of back-to-back
/// changes. A watch that cannot be made, or an older helper, only means the tree stays as it is, so failures
/// retry quietly instead of raising a watcher failure; the first answer after a gap rescans the tree.
public struct SSHFilesWatchSource: LocalFileWatchSource {
  /// One poll of `root` after a position, authorised by whoever builds it; throws what a remote read throws.
  public typealias Poll = @Sendable (LocalFileTreeWatchScope, UInt64) async throws -> SSHFileWatchChanges

  /// The same for the one file a preview shows; nil for a source that follows trees only.
  public typealias PreviewPoll = @Sendable (LocalFilePreviewWatchScope, UInt64) async throws -> SSHFileWatchChanges

  let poll: Poll
  let previewPoll: PreviewPoll?
  let changePacing: Duration
  /// The pause after a failed poll grows from `retryDelay` to `maximumRetryDelay`; a folder the helper cannot
  /// watch waits `maximumRetryDelay` between asks.
  let retryDelay: Duration
  let maximumRetryDelay: Duration

  public init(
    changePacing: Duration = .milliseconds(250), retryDelay: Duration = .seconds(1),
    maximumRetryDelay: Duration = .seconds(10), poll: @escaping Poll, previewPoll: PreviewPoll? = nil
  ) {
    self.poll = poll
    self.previewPoll = previewPoll
    self.changePacing = changePacing
    self.retryDelay = retryDelay
    self.maximumRetryDelay = maximumRetryDelay
  }

  public func stream(for scope: LocalFileWatchScope) async -> AsyncStream<LocalFileWatchSourceItem> {
    let pollRoot: @Sendable (UInt64) async throws -> SSHFileWatchChanges
    let previewedFile: String?
    switch scope {
    case .treeRoot(let tree):
      pollRoot = { [poll] after in try await poll(tree, after) }
      previewedFile = nil
    case .previewPane(let preview):
      guard let previewPoll else { return AsyncStream { $0.finish() } }
      pollRoot = { after in try await previewPoll(preview, after) }
      previewedFile = preview.watchedFilePath
    }
    return AsyncStream { continuation in
      let task = Task {
        let root = scope.watchRootPath
        let prefix = root == "/" ? root : root + "/"
        let absolutePath: (String) -> String = { $0 == "." ? root : prefix + $0 }
        var after: UInt64 = 0
        var lastChange: ContinuousClock.Instant?
        var failures = 0
        var gap = false
        while !Task.isCancelled {
          let change: SSHFileWatchChanges
          do {
            change = try await pollRoot(after)
          } catch {
            guard !Task.isCancelled else { break }
            // The position may belong to a helper that is gone, and the gap may hide a change.
            after = 0
            gap = true
            if previewedFile != nil, error as? SSHRemoteFilesError == .readFailure(.tooBroad) {
              continuation.yield(.rawEvent(scope: scope, kind: .rescan, changedPaths: [root]))
              try? await Task.sleep(for: maximumRetryDelay)
              continue
            }
            failures += 1
            try? await Task.sleep(for: backoff(failures))
            continue
          }
          guard change.watching else {
            after = 0
            gap = true
            if previewedFile != nil {
              // Nothing tells a preview when its file changes in a folder the helper does not
              // watch, so the file is read again at each retry; an unchanged file keeps its
              // content id and shows no change.
              continuation.yield(.rawEvent(scope: scope, kind: .rescan, changedPaths: [root]))
            }
            try? await Task.sleep(for: maximumRetryDelay)
            continue
          }
          failures = 0
          if change.rescan {
            // The helper lost its place. The baseline that follows is where the tree is read again, so
            // nothing between the two goes missing.
            after = 0
            gap = true
            continue
          }
          if let previewedFile {
            // The poll reports the paths changed in the file's folder; only the file's own is a change of it.
            // A baseline reports none, and the file may have changed since it was read.
            if after == 0 {
              continuation.yield(.rawEvent(scope: scope, kind: .rescan, changedPaths: [root]))
            } else if change.changed,
              change.paths.contains(where: { absolutePath($0) == previewedFile })
            {
              continuation.yield(
                .rawEvent(scope: scope, kind: .directoryChanges, changedPaths: [root]))
            }
          } else if after != 0, change.changed, !change.directories.isEmpty {
            continuation.yield(
              .rawEvent(
                scope: scope, kind: .directoryChanges, changedPaths: change.directories.map(absolutePath),
                invalidatedDirectories: change.invalidatedDirectories.map(absolutePath)))
          } else if after != 0 && change.changed || after == 0 && gap {
            continuation.yield(.rawEvent(scope: scope, kind: .rescan, changedPaths: [root]))
          }
          gap = false
          after = change.after
          if change.changed {
            // Back-to-back changes are a storm: take them in a few batches, not one poll per flush.
            if let lastChange, ContinuousClock.now - lastChange < changePacing {
              try? await Task.sleep(for: changePacing)
            }
            lastChange = .now
          }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private func backoff(_ failures: Int) -> Duration {
    min(maximumRetryDelay, retryDelay * (1 << min(failures - 1, 6)))
  }
}
