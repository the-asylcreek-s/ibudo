import Foundation

/// One extra way to run Fetch, Pull or Publish, offered next to the plain action.
public enum GitRemoteSyncVariant: Sendable, Equatable {
  /// Plain Fetch of a remote the user must name.
  case fetch(GitRemoteName)
  /// `nil` lets the policy pick the remote, as plain Fetch does.
  case fetchPrune(GitRemoteName?)
  case fetchAll
  case pullMerge
  case pullRebase
  /// Runs as a local fast-forward of this branch to `upstream` (e.g. `origin/main`); it does not fetch.
  case fastForwardOnly(GitFullRef, upstream: String)
  case publish(GitRemoteName)
  /// Pick a new upstream in the Branches scope.
  case chooseUpstream
  /// Unsets the upstream of this branch; it does not go through the remote-sync policy.
  case unsetUpstream(GitFullRef)
}

public struct GitRemoteSyncVariantAvailability: Sendable, Equatable {
  public let fetch: [GitRemoteSyncVariant]
  public let pull: [GitRemoteSyncVariant]
  public let publish: [GitRemoteSyncVariant]
  public let push: [GitRemoteSyncVariant]
  /// The plain action cannot run until the user names a remote.
  public let fetchRequiresRemote: Bool
  public let publishRequiresRemote: Bool

  public static let none = GitRemoteSyncVariantAvailability(
    fetch: [], pull: [], publish: [], fetchRequiresRemote: false, publishRequiresRemote: false)

  public init(
    fetch: [GitRemoteSyncVariant], pull: [GitRemoteSyncVariant], publish: [GitRemoteSyncVariant],
    push: [GitRemoteSyncVariant] = [],
    fetchRequiresRemote: Bool, publishRequiresRemote: Bool
  ) {
    self.fetch = fetch
    self.pull = pull
    self.publish = publish
    self.push = push
    self.fetchRequiresRemote = fetchRequiresRemote
    self.publishRequiresRemote = publishRequiresRemote
  }
}

extension GitRemoteSyncPolicy {
  public static func variants(for input: GitRemoteSyncPolicyInput) -> GitRemoteSyncVariantAvailability {
    guard case .localRepository(let authority, _, _, _) = input else { return .none }
    let policy = availability(for: input)
    var fetch: [GitRemoteSyncVariant] = []
    var fetchRequiresRemote = false
    switch policy.fetch {
    case .available:
      fetch = [.fetchPrune(nil)]
      if authority.configuredRemoteNames.count >= 2 { fetch.append(.fetchAll) }
    case .requiresRemoteSelection(_, let remotes):
      fetchRequiresRemote = true
      fetch = remotes.flatMap { [.fetch($0), .fetchPrune($0)] } + [.fetchAll]
    case .unavailable:
      break
    }
    var pull: [GitRemoteSyncVariant] = []
    if case .available = policy.pull {
      pull = [.pullMerge, .pullRebase]
      if let ref = authority.localFullRef, let upstream = authority.upstream {
        let branch = upstream.remoteFullRef.rawValue.replacingOccurrences(of: "refs/heads/", with: "", options: .anchored)
        pull.append(.fastForwardOnly(ref, upstream: "\(upstream.remoteName.rawValue)/\(branch)"))
      }
    }
    var publish: [GitRemoteSyncVariant] = []
    var publishRequiresRemote = false
    if case .requiresRemoteSelection(_, let remotes) = policy.publish {
      publishRequiresRemote = true
      publish = remotes.map { .publish($0) }
    }
    var push: [GitRemoteSyncVariant] = []
    if case .available = policy.push {
      push = [.chooseUpstream]
      if let ref = authority.localFullRef, authority.upstream != nil {
        push.append(.unsetUpstream(ref))
      }
    }
    return GitRemoteSyncVariantAvailability(
      fetch: fetch, pull: pull, publish: publish, push: push,
      fetchRequiresRemote: fetchRequiresRemote, publishRequiresRemote: publishRequiresRemote)
  }

  /// Why deleting a branch on `remote` cannot start now, or nil when it can.
  /// Whether the branch is the remote's default is read from the remote when the delete runs.
  public static func deleteRemoteBranchUnavailableReason(
    remote: GitRemoteName, for input: GitRemoteSyncPolicyInput
  ) -> GitRemoteSyncUnavailableReason? {
    switch input {
    case .noRepository:
      return .noRepository
    case .remoteContext:
      return .remoteContext
    case .localRepository(let authority, let isBusy, let isAuthorityStale, let block):
      if isBusy { return .busy }
      if isAuthorityStale { return .staleAuthority }
      if block?.repositoryID == authority.repositoryID { return .unresolvedOutcome }
      return authority.configuredRemoteNames.contains(remote) ? nil : .noRemotes
    }
  }
}
