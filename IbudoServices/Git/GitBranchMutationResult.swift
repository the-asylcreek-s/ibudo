import IbudoCore

public enum GitBranchMutationResult: Sendable, Equatable {
  case refused(GitContractError)
  case commandStarted(
    GitCommandStartedDisposition,
    refreshDomains: Set<GitOperationRefreshDomain>
  )

  case possiblyDispatched(
    GitCommandStartedDisposition,
    refreshDomains: Set<GitOperationRefreshDomain>
  )

  public var mayHaveMutated: Bool {
    if case .refused = self { return false }
    return true
  }

  public var commandStarted: Bool {
    if case .commandStarted = self { return true }
    return false
  }

  public var refreshDomains: Set<GitOperationRefreshDomain> {
    switch self {
    case .refused:
      []
    case .commandStarted(_, let refreshDomains), .possiblyDispatched(_, let refreshDomains):
      refreshDomains
    }
  }
}
