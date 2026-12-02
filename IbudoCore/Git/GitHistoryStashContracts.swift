import Foundation

public enum CapturedDiffSource: Sendable, Codable, Equatable, Hashable {
  public static let uncommittedDocumentSourceKey = "git-changes:uncommitted"

  /// Staged and unstaged working-tree changes, shown together per path.
  case uncommitted
  case commit(objectID: GitObjectID)
  case stash(ref: String, objectID: GitObjectID)
  /// The branch diff: `base` against the merge base with `against` (IBD-360).
  case branch(GitBranchScopeRefs)

  public func hasSameStableIdentity(as other: Self) -> Bool {
    switch (self, other) {
    case (.uncommitted, .uncommitted):
      true
    case (.commit(let objectID), .commit(let otherObjectID)):
      objectID == otherObjectID
    case (.stash(_, let objectID), .stash(_, let otherObjectID)):
      objectID == otherObjectID
    case (.branch(let refs), .branch(let otherRefs)):
      refs == otherRefs
    default:
      false
    }
  }

  public var requiredRefreshSlices: Set<GitRepositoryRefreshSlice> {
    switch self {
    case .uncommitted:
      [.workingTree]
    case .commit:
      [.history]
    case .stash:
      [.stash]
    // A branch pane reads everything itself, on load, ref change and manual refresh.
    case .branch:
      []
    }
  }

  public var acquisitionIdentity: CapturedDiffSourceIdentity {
    switch self {
    case .uncommitted:
      .uncommitted
    case .commit(let objectID):
      .commit(objectID: objectID)
    case .stash(_, let objectID):
      .stash(objectID: objectID)
    case .branch(let refs):
      .branch(refs)
    }
  }

  private enum CodingKeys: String, CodingKey {
    case kind
    case objectID
    case ref
    case base
    case against
  }

  private enum Kind: String, Codable {
    case uncommitted
    // Written before IBD-357 together with an unstaged/staged `mode`; both read as uncommitted.
    case legacyWorkingTree = "working_tree"
    case commit
    case stash
    case branch
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(Kind.self, forKey: .kind) {
    case .uncommitted, .legacyWorkingTree:
      self = .uncommitted
    case .commit:
      self = .commit(objectID: try container.decode(GitObjectID.self, forKey: .objectID))
    case .stash:
      self = .stash(
        ref: try container.decode(String.self, forKey: .ref),
        objectID: try container.decode(GitObjectID.self, forKey: .objectID)
      )
    case .branch:
      self = .branch(
        GitBranchScopeRefs(
          base: try container.decodeIfPresent(String.self, forKey: .base),
          against: try container.decodeIfPresent(String.self, forKey: .against)))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .uncommitted:
      try container.encode(Kind.uncommitted, forKey: .kind)
    case .commit(let objectID):
      try container.encode(Kind.commit, forKey: .kind)
      try container.encode(objectID, forKey: .objectID)
    case .stash(let ref, let objectID):
      try container.encode(Kind.stash, forKey: .kind)
      try container.encode(ref, forKey: .ref)
      try container.encode(objectID, forKey: .objectID)
    case .branch(let refs):
      try container.encode(Kind.branch, forKey: .kind)
      try container.encodeIfPresent(refs.base, forKey: .base)
      try container.encodeIfPresent(refs.against, forKey: .against)
    }
  }
}

/// The two sides of a branch diff, as full ref names (`refs/heads/x`, `refs/remotes/origin/x`).
public struct GitBranchScopeRefs: Sendable, Codable, Equatable, Hashable {
  /// Nil is the checkout: the current branch, or HEAD when detached. Includes uncommitted work.
  public var base: String?
  /// Nil is Automatic: the repository's default branch, resolved on every read.
  public var against: String?

  public init(base: String? = nil, against: String? = nil) {
    self.base = base
    self.against = against
  }
}

public enum CapturedDiffSourceIdentity: Sendable, Equatable, Hashable {
  case uncommitted
  case commit(objectID: GitObjectID)
  case stash(objectID: GitObjectID)
  case branch(GitBranchScopeRefs)

  public var diagnosticName: String {
    switch self {
    case .uncommitted: "uncommitted"
    case .commit: "commit"
    case .stash: "stash"
    case .branch: "branch"
    }
  }
}

public struct GitHistoryPresentationID: Sendable, Codable, Equatable, Hashable {
  public let token: UUID

  public init() {
    token = UUID()
  }
}

public struct GitStashPresentationID: Sendable, Codable, Equatable, Hashable {
  public let token: UUID

  public init() {
    token = UUID()
  }
}

public enum GitStashCreateTarget: String, Sendable, Equatable, Hashable, CaseIterable {
  case tracked
  case trackedKeepingIndex = "tracked_keeping_index"
  case includeUntracked = "include_untracked"
  case staged
  case validatedUnstaged = "validated_unstaged"
}

public enum GitStashCreateUnavailableReason: String, Sendable, Equatable, Hashable {
  case noEligibleChanges = "no_eligible_changes"
  case conflicted
  case unsupported
}

public enum GitStashCreateTargetAvailability: Sendable, Equatable, Hashable {
  case available
  case unavailable(GitStashCreateUnavailableReason)
}

public enum GitWorkingTreeSupportState: Sendable, Equatable, Hashable {
  case supported
  case unsupported
}

public enum GitStashCreateTargetPolicy {
  public static func availability(
    of target: GitStashCreateTarget,
    in snapshot: GitWorkingTreeSnapshot,
    supportState: GitWorkingTreeSupportState = .supported
  ) -> GitStashCreateTargetAvailability {
    guard supportState == .supported else {
      return .unavailable(.unsupported)
    }
    guard !snapshot.hasConflicts else {
      return .unavailable(.conflicted)
    }

    let isEligible: Bool
    switch target {
    case .tracked:
      isEligible = snapshot.hasTrackedStagedChanges || snapshot.hasTrackedUnstagedChanges
    case .trackedKeepingIndex:
      isEligible = snapshot.hasTrackedStagedChanges || snapshot.hasTrackedUnstagedChanges
    case .validatedUnstaged:
      isEligible = snapshot.hasTrackedUnstagedChanges
    case .includeUntracked:
      isEligible =
        snapshot.hasTrackedStagedChanges
        || snapshot.hasTrackedUnstagedChanges
        || snapshot.hasUntrackedChanges
    case .staged:
      isEligible = snapshot.hasTrackedStagedChanges
    }
    return isEligible ? .available : .unavailable(.noEligibleChanges)
  }
}

public enum GitStashActionKind: String, Sendable, Equatable, Hashable, CaseIterable {
  case apply
  case pop
  case drop
}

public struct GitStashConfirmationBinding: Sendable, Equatable, Hashable {
  public let repositoryID: GitRepositoryID
  public let action: GitStashActionKind
  public let stashObjectID: GitObjectID
  public let stateGeneration: Int

  public init(
    repositoryID: GitRepositoryID,
    action: GitStashActionKind,
    stashObjectID: GitObjectID,
    stateGeneration: Int
  ) {
    self.repositoryID = repositoryID
    self.action = action
    self.stashObjectID = stashObjectID
    self.stateGeneration = stateGeneration
  }
}

public struct GitStashConfirmationID:
  Sendable, Equatable, Hashable, RawRepresentable
{
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }
}

public enum GitStashConfirmationDecision: Sendable, Equatable {
  case authorized
  case missing
  case mismatched
  case replayed
}

public struct GitStashConfirmationAuthority: Sendable, Equatable {
  private var issued: [GitStashConfirmationID: GitStashConfirmationBinding] = [:]
  private var consumed: Set<GitStashConfirmationID> = []

  public init() {}

  @discardableResult
  public mutating func issue(
    _ id: GitStashConfirmationID,
    binding: GitStashConfirmationBinding
  ) -> Bool {
    guard issued[id] == nil, !consumed.contains(id) else { return false }
    issued[id] = binding
    return true
  }

  public mutating func consume(
    _ id: GitStashConfirmationID,
    matching expectedBinding: GitStashConfirmationBinding
  ) -> GitStashConfirmationDecision {
    if consumed.contains(id) {
      return .replayed
    }
    guard let binding = issued.removeValue(forKey: id) else {
      return .missing
    }
    consumed.insert(id)
    return binding == expectedBinding ? .authorized : .mismatched
  }

  @discardableResult
  public mutating func revoke(_ id: GitStashConfirmationID) -> Bool {
    issued.removeValue(forKey: id) != nil
  }

  public var issuedCount: Int { issued.count }
  public var consumedCount: Int { consumed.count }
}
