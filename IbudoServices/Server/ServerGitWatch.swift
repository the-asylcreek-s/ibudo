import Foundation
import IbudoCore

extension ServerGitService {
  private struct WatchRequest: Encodable, Sendable {
    let repository: String
    let root: String
    let after: [UInt64]
  }
  private struct WatchReply: Decodable, Sendable {
    let after: [UInt64]?
    let changed: Bool
    let droppedDetail: Bool
  }

  private typealias OpenWatch = (binding: ServerGitRepositoryBinding, cursor: [UInt64])

  public func startWatching(
    _ layout: GitRepositoryWatchLayout, retryDelay: Duration = .seconds(2)
  ) async -> any GitRepositoryWatchSubscription {
    let opened: OpenWatch?
    do {
      opened = try await openWatch(layout.repositoryID)
    } catch where Self.watchCanRecover(error) {
      // A lost reply or a restarted server says nothing about the repository,
      // and nothing starts a failed watch again, so the task below keeps trying.
      opened = nil
    } catch {
      return ServerGitWatchSubscription(
        items: AsyncStream { $0.finish() },
        startOutcome: .failed(diagnosticCode: "server_git_watch_unavailable"), task: nil)
    }
    let (items, continuation) = AsyncStream<GitRepositoryWatchItem>.makeStream(
      bufferingPolicy: .bufferingNewest(16))
    let task = Task {
      var open = opened
      // A watch that completed at least one poll and then lost a reply reopens at once;
      // if the next poll fails before completing, back off so broken watches cannot tight-loop.
      var completedPollSinceOpen = false
      var reopensAtOnce = false
      defer { continuation.finish() }
      while !Task.isCancelled {
        do {
          guard let current = open else {
            if reopensAtOnce {
              reopensAtOnce = false
            } else {
              try await Task.sleep(for: retryDelay)
            }
            open = try await openWatch(layout.repositoryID)
            completedPollSinceOpen = false
            // The gap may hide a change.
            continuation.yield(.signal(.droppedDetail))
            continue
          }
          let next = try await watch(current.binding, after: current.cursor)
          completedPollSinceOpen = true
          if next.changed || next.after == nil
            || zip(current.cursor, next.after ?? []).contains(where: { $1 < $0 })
          {
            continuation.yield(.signal(.droppedDetail))
          }
          open = (current.binding, next.after ?? [])
        } catch where Self.watchCanRecover(error) && !Task.isCancelled {
          if case ServerServiceError.staleIdentity = error, let open {
            invalidate(open.binding.identity)
          }
          reopensAtOnce = open != nil && completedPollSinceOpen
          completedPollSinceOpen = false
          open = nil
        } catch {
          if !Task.isCancelled {
            if let open { invalidate(open.binding.identity) }
            continuation.yield(.signal(.failure("server_git_watch_unavailable")))
          }
          return
        }
      }
    }
    continuation.onTermination = { _ in task.cancel() }
    return ServerGitWatchSubscription(
      items: items, startOutcome: .started(at: Date()), task: task)
  }

  /// Binds the repository and takes the cursor that later waits continue from.
  private func openWatch(_ repositoryID: GitRepositoryID) async throws -> OpenWatch {
    let binding = try await binding(for: repositoryID)
    do {
      return (binding, try await watch(binding, after: []).after ?? [])
    } catch ServerServiceError.staleIdentity {
      invalidate(binding.identity)
      throw ServerServiceError.staleIdentity
    }
  }

  private static func watchCanRecover(_ error: Error) -> Bool {
    switch error {
    case ServerServiceError.timeout, ServerServiceError.disconnected, ServerServiceError.transport,
      ServerServiceError.staleIdentity, GitRemoteTransportError.staleContext,
      // Rebinding found the server but lost its discovery, which only reads.
      GitRemoteTransportError.interrupted:
      true
    default: false
    }
  }

  private func watch(_ binding: ServerGitRepositoryBinding, after: [UInt64]) async throws
    -> WatchReply
  {
    guard isCurrent(binding) else { throw GitRemoteTransportError.staleContext }
    return try await client.execute(
      method: "git.watch",
      payload: WatchRequest(
        repository: binding.repository.token, root: binding.repository.root, after: after),
      identity: binding.identity, timeout: 30, returning: WatchReply.self
    ).value
  }
}

private struct ServerGitWatchSubscription: GitRepositoryWatchSubscription {
  let items: AsyncStream<GitRepositoryWatchItem>
  let startOutcome: GitRepositoryWatchStartOutcome
  let task: Task<Void, Never>?
  func stop() { task?.cancel() }
}
