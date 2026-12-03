import Foundation

extension CapturedDiffSource {
  public var isBranch: Bool {
    if case .branch = self { return true }
    return false
  }
}

extension GitBranchScopeRefs {
  /// `main` for `refs/heads/main`, `origin/main` for `refs/remotes/origin/main`.
  public static func displayName(_ fullRefName: String) -> String {
    for prefix in ["refs/heads/", "refs/remotes/", "refs/"] where fullRefName.hasPrefix(prefix) {
      return String(fullRefName.dropFirst(prefix.count))
    }
    return fullRefName
  }

  /// Bar label for the base side. The checkout is the current branch, or HEAD when detached.
  public func baseTitle(currentBranch: String?) -> String {
    (base ?? currentBranch).map(Self.displayName) ?? "HEAD"
  }

  /// Bar label for the against side. Automatic shows the branch it resolved to, as the base shows the
  /// checked-out branch; before the first read, or with no default branch, a neutral label.
  public func againstTitle(resolvedAutomatic: String?) -> String {
    against.map(Self.displayName) ?? resolvedAutomatic ?? "Default branch"
  }
}

/// One branch name in the ref picker. Where the primary remote has the same name, the row offers
/// both refs; a branch that exists only on a remote has `localRef == nil`.
public struct GitBranchScopeRefRow: Sendable, Equatable, Identifiable {
  public let name: String
  public let localRef: String?
  public let remoteRef: String?

  public var id: String { name }
  public var isRemoteOnly: Bool { localRef == nil }
  public var hasBoth: Bool { localRef != nil && remoteRef != nil }

  public func contains(_ fullRefName: String?) -> Bool {
    fullRefName != nil && (fullRefName == localRef || fullRefName == remoteRef)
  }
}

/// The ref picker's rows, built from the branch list the repository already reads (`for-each-ref`).
public struct GitBranchScopeRefList: Sendable, Equatable {
  public let rows: [GitBranchScopeRefRow]

  /// The primary remote is `origin` when it has branches, otherwise the first remote seen. Its branches
  /// pair with local ones by name; branches on other remotes get their own rows (`upstream/x`).
  public init(entries: [GitBranchEntry]) {
    let remotes = entries.compactMap { $0.kind == .remoteTracking ? $0.remoteName : nil }
    let primary = remotes.contains("origin") ? "origin" : remotes.first
    var local: [String: String] = [:]
    var remote: [String: String] = [:]
    for entry in entries {
      switch entry.kind {
      case .local:
        local[entry.localName] = entry.fullRefName
      case .remoteTracking where entry.remoteName == primary:
        remote[entry.localName] = entry.fullRefName
      case .remoteTracking:
        remote[entry.remoteQualifiedDisplayName] = entry.fullRefName
      }
    }
    rows = Set(local.keys).union(remote.keys).sorted {
      $0.localizedStandardCompare($1) == .orderedAscending
    }.map { GitBranchScopeRefRow(name: $0, localRef: local[$0], remoteRef: remote[$0]) }
  }

  public func filtered(by query: String) -> [GitBranchScopeRefRow] {
    let query = query.trimmingCharacters(in: .whitespaces)
    guard !query.isEmpty else { return rows }
    return rows.filter { $0.name.localizedCaseInsensitiveContains(query) }
  }
}

/// What a branch diff read resolved, for the bar and the empty states.
public struct GitBranchDiffResolution: Sendable, Equatable {
  public enum Outcome: Sendable, Equatable {
    case compared
    /// Automatic found no default branch to compare against.
    case noAgainstRef
    /// The two sides share no commit, so there is no merge base.
    case noCommonHistory
  }

  /// The against side's display name; for Automatic, what it resolved to.
  public let against: String?
  public let outcome: Outcome
  /// The base is the checkout, so the diff includes uncommitted work and untracked files.
  public let includesWorkingTree: Bool
  /// The checked-out branch's full ref; nil when HEAD is detached.
  public let currentBranch: String?

  public init(
    against: String?, outcome: Outcome, includesWorkingTree: Bool, currentBranch: String? = nil
  ) {
    self.currentBranch = currentBranch
    self.against = against
    self.outcome = outcome
    self.includesWorkingTree = includesWorkingTree
  }
}
