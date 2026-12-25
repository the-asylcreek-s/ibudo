import Foundation
import IbudoCore

extension ServerGitService {
  private struct WatchRequest: Encodable, Sendable {
    let repository: String
    let root: String
    let after: [UInt64]
    /// Absent means `all`, which servers without scopes already do.
    let scope: String?
    let noise: [String]?
  }
  struct WatchReply: Decodable, Sendable {
    let after: [UInt64]?
    let changed: Bool
    let droppedDetail: Bool
    /// Absent from servers that cannot name what changed; those set `droppedDetail`.
    let roles: [String]?
    /// The files behind a `workingTree` role. Absent when anything may have changed.
    let paths: [String]?
    /// False when an SSH host's helper cannot watch the repository; absent from everything else.
    let watching: Bool?
  }

  private struct WatchUnsupported: Error {}

  private typealias OpenWatch = (binding: ServerGitRepositoryBinding, cursor: [UInt64])

  public func startWatching(
    _ repositoryID: GitRepositoryID, scope: GitRepositoryWatchScope = .all,
    retryDelay: Duration = .seconds(2), changePacing: Duration = .milliseconds(250)
  ) async -> any GitRepositoryWatchSubscription {
    let opened: OpenWatch?
    do {
      opened = try await openWatch(repositoryID, scope: scope)
    } catch where Self.watchCanRecover(error) {
      // A lost reply or a restarted server says nothing about the repository,
      // and nothing starts a failed watch again, so the task below keeps trying.
      opened = nil
    } catch {
      return ServerGitWatchSubscription(
        items: AsyncStream { $0.finish() },
        startOutcome: .failed(diagnosticCode: watchFailureCode(error)), task: nil)
    }
    let (items, continuation) = AsyncStream<GitRepositoryWatchItem>.makeStream(
      bufferingPolicy: .bufferingNewest(16))
    let task = Task {
      var open = opened
      var lastChange: ContinuousClock.Instant?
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
            open = try await openWatch(repositoryID, scope: scope)
            completedPollSinceOpen = false
            // The gap may hide a change.
            continuation.yield(.signal(.droppedDetail))
            continue
          }
          let next = try await watch(current.binding, after: current.cursor, scope: scope)
          completedPollSinceOpen = true
          let signals = Self.signals(for: next, after: current.cursor)
          for signal in signals {
            continuation.yield(.signal(signal))
          }
          open = (current.binding, next.after ?? [])
          if !signals.isEmpty {
            // Back-to-back changes are a storm: take them in a few batches, not one poll per flush.
            if let lastChange, ContinuousClock.now - lastChange < changePacing {
              try await Task.sleep(for: changePacing)
            }
            lastChange = .now
          }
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
            continuation.yield(.signal(.failure(watchFailureCode(error))))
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
  private func openWatch(
    _ repositoryID: GitRepositoryID, scope: GitRepositoryWatchScope
  ) async throws -> OpenWatch {
    let binding = try await binding(for: repositoryID)
    do {
      return (binding, try await watch(binding, after: [], scope: scope).after ?? [])
    } catch ServerServiceError.staleIdentity {
      invalidate(binding.identity)
      throw ServerServiceError.staleIdentity
    }
  }

  /// One signal per changed role, or a full refresh when the server dropped detail, the
  /// cursors were lost, or a change names no role.
  static func signals(for reply: WatchReply, after cursor: [UInt64]) -> [GitRepositoryWatchSignal] {
    let changedPaths = reply.paths.map { GitChangedPaths.paths(Set($0)) } ?? .all
    let roleSignals = (reply.roles ?? []).map { Self.signal(forRole: $0, changedPaths: changedPaths) }
    let cursorLost =
      reply.after == nil || zip(cursor, reply.after ?? []).contains(where: { $1 < $0 })
    if reply.droppedDetail || cursorLost || (reply.changed && roleSignals.isEmpty) {
      return [.droppedDetail]
    }
    return roleSignals
  }

  private static func signal(
    forRole role: String, changedPaths: GitChangedPaths
  ) -> GitRepositoryWatchSignal {
    switch role {
    case "head": .headReplacement
    case "refs": .refsChanged
    case "packedRefs": .packedRefsChanged
    case "config": .configChanged
    case "index": .indexReplacement
    case "stash": .stashRefChanged
    case "workingTree": .worktreeContent(.changed, paths: changedPaths)
    default: .unknown
    }
  }

  /// The server rejecting the bound root, or no longer discovering it, means the repository is
  /// gone; anything else is a watch that failed for a reason the repository does not explain.
  private func watchFailureCode(_ error: Error) -> String {
    switch error {
    case ServerServiceError.remote(code: gitWatchInvalidRepositoryCode, _),
      GitRemoteTransportError.invalidRepository:
      gitWatchInvalidRepositoryCode
    case is WatchUnsupported, ServerServiceError.unsupported, ServerServiceError.remote("unsupported_method", _):
      // Only an SSH host can lack the watch: a local server always has it.
      sshConnection == nil ? "server_git_watch_unavailable" : gitWatchUnsupportedCode
    default:
      "server_git_watch_unavailable"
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

  private func watch(
    _ binding: ServerGitRepositoryBinding, after: [UInt64], scope: GitRepositoryWatchScope
  ) async throws -> WatchReply {
    guard isCurrent(binding) else { throw GitRemoteTransportError.staleContext }
    let noise = await sshWatchNoise?()
    let reply = try await execute(
      method: "git.watch",
      payload: WatchRequest(
        repository: binding.repository.token, root: binding.repository.root, after: after,
        scope: scope == .all ? nil : scope.rawValue, noise: noise),
      identity: binding.identity, timeout: UnixServerServiceTransport.maxTimeout,
      returning: WatchReply.self
    ).value
    if reply.watching == false { throw WatchUnsupported() }
    return reply
  }
}

private struct ServerGitWatchSubscription: GitRepositoryWatchSubscription {
  let items: AsyncStream<GitRepositoryWatchItem>
  let startOutcome: GitRepositoryWatchStartOutcome
  let task: Task<Void, Never>?
  func stop() { task?.cancel() }
}
