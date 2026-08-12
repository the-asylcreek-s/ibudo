import Foundation
import IbudoCore

public enum GitHubRepositoryOwnerKind: String, Codable, Sendable {
  case user = "User"
  case organization = "Organization"
  case unknown
}

public struct GitHubCreateHeadObservation: Equatable, Sendable {
  public let identity: GitHubHeadRefIdentity
  public let ownerKind: GitHubRepositoryOwnerKind
  public let ownerLogin: String

  public var repositoryID: GitHubRepositoryID { identity.repositoryID }
  public var fullRef: String { identity.fullRef }
  public var objectID: GitObjectID? { identity.objectID }

  public init(
    repositoryID: GitHubRepositoryID, fullRef: String, objectID: GitObjectID?,
    ownerKind: GitHubRepositoryOwnerKind, ownerLogin: String
  ) throws {
    let identity = try GitHubHeadRefIdentity(
      repositoryID: repositoryID, fullRef: fullRef, objectID: objectID)
    guard !ownerLogin.isEmpty, ownerLogin.count <= 256 else {
      throw GitHubContractValidationError.malformed("ownerLogin")
    }
    self.identity = identity
    self.ownerKind = ownerKind
    self.ownerLogin = ownerLogin
  }

}

public struct GitHubCreateConsequenceIdentity: Equatable, Sendable {
  public let baseRepositoryID: GitHubRepositoryID
  public let baseRefName: String
  public let headRepositoryID: GitHubRepositoryID
  public let headFullRef: String
  public let headObjectID: GitObjectID

  public init(
    baseRepositoryID: GitHubRepositoryID, baseRefName: String,
    headRepositoryID: GitHubRepositoryID, headFullRef: String,
    headObjectID: GitObjectID
  ) throws {
    guard baseRepositoryID.host == headRepositoryID.host,
      headFullRef.hasPrefix("refs/heads/")
    else { throw GitHubContractValidationError.malformed("createConsequenceIdentity") }
    self.baseRepositoryID = baseRepositoryID
    self.baseRefName = try GitHubMetadataValidator.refName(
      baseRefName, field: "baseRefName")
    self.headRepositoryID = headRepositoryID
    self.headFullRef = try GitHubMetadataValidator.refName(
      headFullRef, field: "headFullRef")
    self.headObjectID = headObjectID
  }

  public var headRefName: String {
    String(headFullRef.dropFirst("refs/heads/".count))
  }
}

public struct GitHubCreateUpstreamObservation: Equatable, Sendable {
  public let remoteName: String
  public let repositoryID: GitHubRepositoryID
  public let remoteTrackingFullRef: String
  public let objectID: GitObjectID
  public let ahead: Int
  public let behind: Int

  public init(
    remoteName: String, repositoryID: GitHubRepositoryID,
    remoteTrackingFullRef: String, objectID: GitObjectID,
    ahead: Int, behind: Int
  ) {
    self.remoteName = remoteName
    self.repositoryID = repositoryID
    self.remoteTrackingFullRef = remoteTrackingFullRef
    self.objectID = objectID
    self.ahead = ahead
    self.behind = behind
  }
}

public struct GitHubCreateRemoteObservation: Equatable, Sendable {
  public let remoteName: String
  public let repositoryID: GitHubRepositoryID
  public let remoteTrackingFullRef: String
  public let objectID: GitObjectID?

  public init(
    remoteName: String, repositoryID: GitHubRepositoryID,
    remoteTrackingFullRef: String, objectID: GitObjectID?
  ) {
    self.remoteName = remoteName
    self.repositoryID = repositoryID
    self.remoteTrackingFullRef = remoteTrackingFullRef
    self.objectID = objectID
  }
}

public struct GitHubCreatePolicyInput: Equatable, Sendable {
  public let localRepositoryID: GitRepositoryID
  public let contextGeneration: Int
  public let localFullRef: String?
  public let localHeadObjectID: GitObjectID
  public let baseRepositoryID: GitHubRepositoryID
  public let baseRefName: String
  public let headRepositoryID: GitHubRepositoryID
  public let headFullRef: String
  public let existingPullRequest: Bool
  public let upstream: GitHubCreateUpstreamObservation?
  public let selectedRemote: GitHubCreateRemoteObservation?

  public init(
    localRepositoryID: GitRepositoryID, contextGeneration: Int, localFullRef: String?,
    localHeadObjectID: GitObjectID, baseRepositoryID: GitHubRepositoryID,
    baseRefName: String, headRepositoryID: GitHubRepositoryID, headFullRef: String,
    existingPullRequest: Bool, upstream: GitHubCreateUpstreamObservation?,
    selectedRemote: GitHubCreateRemoteObservation?
  ) throws {
    guard contextGeneration >= 0, !baseRefName.isEmpty,
      headFullRef.hasPrefix("refs/heads/")
    else { throw GitHubContractValidationError.malformed("createPolicyInput") }
    self.localRepositoryID = localRepositoryID
    self.contextGeneration = contextGeneration
    self.localFullRef = localFullRef
    self.localHeadObjectID = localHeadObjectID
    self.baseRepositoryID = baseRepositoryID
    self.baseRefName = baseRefName
    self.headRepositoryID = headRepositoryID
    self.headFullRef = headFullRef
    self.existingPullRequest = existingPullRequest
    self.upstream = upstream
    self.selectedRemote = selectedRemote
  }
}

public enum GitHubCreateUnavailableReason: Equatable, Sendable {
  case detachedHead
  case existingPullRequest
  case unsupportedHeadOwner
  case headIdentityMismatch
  case behindUpstream
  case invalidUpstream
  case remoteSelectionRequired
  case liveTrackingMismatch
}

public enum GitHubCreatePolicyDecision: Equatable, Sendable {
  case authorized(GitHubCreatePublishPlan)
  case unavailable(GitHubCreateUnavailableReason)

  public var publishPlan: GitHubCreatePublishPlan? {
    guard case .authorized(let plan) = self else { return nil }
    return plan
  }
}

public enum GitHubCreatePolicy {
  public static func authorize(
    _ input: GitHubCreatePolicyInput, liveHead: GitHubCreateHeadObservation
  ) -> GitHubCreatePolicyDecision {
    guard input.localFullRef != nil else {
      return .unavailable(.detachedHead)
    }
    guard !input.existingPullRequest else { return .unavailable(.existingPullRequest) }
    guard supportsHeadOwner(input, liveHead: liveHead) else {
      return .unavailable(.unsupportedHeadOwner)
    }
    let expectedOwner = input.headRepositoryID.nameWithOwner.split(separator: "/")[0]
    guard liveHead.repositoryID == input.headRepositoryID,
      liveHead.fullRef == input.headFullRef,
      liveHead.ownerLogin.lowercased() == expectedOwner.lowercased()
    else { return .unavailable(.headIdentityMismatch) }

    if let upstream = input.upstream {
      guard validRemoteName(upstream.remoteName),
        upstream.repositoryID == input.headRepositoryID,
        upstream.remoteTrackingFullRef
          == trackingRef(remoteName: upstream.remoteName, headFullRef: input.headFullRef)
      else {
        return .unavailable(.headIdentityMismatch)
      }
      guard upstream.ahead >= 0, upstream.behind >= 0 else {
        return .unavailable(.invalidUpstream)
      }
      guard upstream.behind == 0 else { return .unavailable(.behindUpstream) }
      guard liveHead.objectID == upstream.objectID else {
        return .unavailable(.liveTrackingMismatch)
      }
      if upstream.ahead == 0 {
        guard upstream.objectID == input.localHeadObjectID else {
          return .unavailable(.invalidUpstream)
        }
        return .authorized(.none(head: liveHead.identity))
      }
      guard upstream.objectID != input.localHeadObjectID else {
        return .unavailable(.invalidUpstream)
      }
      return .authorized(.push(remoteName: upstream.remoteName, head: liveHead.identity))
    }

    guard let remote = input.selectedRemote else {
      return .unavailable(.remoteSelectionRequired)
    }
    guard validRemoteName(remote.remoteName),
      remote.repositoryID == input.headRepositoryID,
      remote.remoteTrackingFullRef
        == trackingRef(remoteName: remote.remoteName, headFullRef: input.headFullRef)
    else { return .unavailable(.headIdentityMismatch) }
    if liveHead.objectID == input.localHeadObjectID {
      guard remote.objectID == nil || remote.objectID == liveHead.objectID else {
        return .unavailable(.liveTrackingMismatch)
      }
      return .authorized(.none(head: liveHead.identity))
    }
    guard liveHead.objectID == nil, remote.objectID == nil else {
      return .unavailable(.liveTrackingMismatch)
    }
    return .authorized(.publish(remoteName: remote.remoteName, head: liveHead.identity))
  }

  static func supportsHeadOwner(
    _ input: GitHubCreatePolicyInput, liveHead: GitHubCreateHeadObservation
  ) -> Bool {
    liveHead.ownerKind == .user
      || (liveHead.ownerKind == .organization
        && input.headRepositoryID == input.baseRepositoryID)
  }

  private static func validRemoteName(_ value: String) -> Bool {
    !value.isEmpty && !value.hasPrefix("-")
      && !value.contains(where: \Character.isWhitespace)
      && !value.contains(":") && !value.contains("\\")
  }

  private static func trackingRef(remoteName: String, headFullRef: String) -> String {
    let shortRef = String(headFullRef.dropFirst("refs/heads/".count))
    return "refs/remotes/\(remoteName)/\(shortRef)"
  }
}
