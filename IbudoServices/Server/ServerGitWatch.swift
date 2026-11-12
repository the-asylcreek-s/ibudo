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

  public func startWatching(_ layout: GitRepositoryWatchLayout) async
    -> any GitRepositoryWatchSubscription
  {
    do {
      let binding = try await binding(for: layout.repositoryID)
      let first = try await watch(binding, after: [])
      let (items, continuation) = AsyncStream<GitRepositoryWatchItem>.makeStream(
        bufferingPolicy: .bufferingNewest(16))
      let task = Task {
        var cursor = first.after ?? []
        defer { continuation.finish() }
        while !Task.isCancelled {
          do {
            let next = try await watch(binding, after: cursor)
            if next.changed || next.after == nil
              || zip(cursor, next.after ?? []).contains(where: { $1 < $0 })
            {
              continuation.yield(.signal(.droppedDetail))
            }
            cursor = next.after ?? []
          } catch {
            if !Task.isCancelled {
              invalidate(binding.identity)
              continuation.yield(.signal(.failure("server_git_watch_unavailable")))
            }
            return
          }
        }
      }
      continuation.onTermination = { _ in task.cancel() }
      return ServerGitWatchSubscription(
        items: items, startOutcome: .started(at: Date()), task: task)
    } catch {
      return ServerGitWatchSubscription(
        items: AsyncStream { $0.finish() },
        startOutcome: .failed(diagnosticCode: "server_git_watch_unavailable"), task: nil)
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
