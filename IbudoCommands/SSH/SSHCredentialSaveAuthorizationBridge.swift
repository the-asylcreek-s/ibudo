import Foundation
import IbudoCore

public struct SSHCredentialSaveAuthorizationSnapshot: Sendable, Equatable {
  public let actionID: ActionID
  public let profileID: UUID?
  public let expectedRevision: SSHProfileRevision?
  public let draft: SSHProfileEditableDraft

  private init(
    actionID: ActionID,
    profileID: UUID?,
    expectedRevision: SSHProfileRevision?,
    draft: SSHProfileEditableDraft
  ) {
    self.actionID = actionID
    self.profileID = profileID
    self.expectedRevision = expectedRevision
    self.draft = draft
  }

  public static func create(actionID: ActionID, draft: SSHProfileEditableDraft) -> Self {
    Self(actionID: actionID, profileID: nil, expectedRevision: nil, draft: draft)
  }

  public static func update(
    actionID: ActionID,
    profileID: UUID,
    expectedRevision: SSHProfileRevision,
    draft: SSHProfileEditableDraft
  ) -> Self {
    Self(
      actionID: actionID,
      profileID: profileID,
      expectedRevision: expectedRevision,
      draft: draft)
  }
}

public enum SSHCredentialSaveAuthorizationResult<Request: Sendable>: Sendable {
  case authorized(Request)
  case requiresConfirmation(ActionConfirmationPrompt)
  case rejected
}

extension SSHCredentialSaveAuthorizationResult: Equatable where Request: Equatable {}

public final class SSHCredentialSaveAuthorizationBridge<Request: Sendable>: @unchecked Sendable {
  private struct Pending {
    let request: Request
    let snapshot: SSHCredentialSaveAuthorizationSnapshot
    let confirmationID: ActionConfirmationID
  }

  private let lock = NSLock()
  private let snapshot: @Sendable (Request) -> SSHCredentialSaveAuthorizationSnapshot
  private var pending: Pending?

  public init(
    snapshot: @escaping @Sendable (Request) -> SSHCredentialSaveAuthorizationSnapshot
  ) {
    self.snapshot = snapshot
  }

  public func begin(
    request: Request,
    currentDraft: SSHProfileEditableDraft?
  ) -> SSHCredentialSaveAuthorizationResult<Request> {
    let snapshot = snapshot(request)
    let requiresAcknowledgement: Bool
    if let expectedRevision = snapshot.expectedRevision {
      guard let currentDraft else {
        invalidate()
        return .rejected
      }
      requiresAcknowledgement =
        SSHCommandConfirmationSnapshotInput.update(
          expectedRevision: expectedRevision,
          previous: currentDraft,
          draft: snapshot.draft
        ).requiresAcknowledgement
    } else {
      guard snapshot.profileID == nil, currentDraft == nil else {
        invalidate()
        return .rejected
      }
      requiresAcknowledgement =
        SSHCommandConfirmationSnapshotInput.create(
          draft: snapshot.draft
        ).requiresAcknowledgement
    }
    guard requiresAcknowledgement else {
      invalidate()
      return .authorized(request)
    }
    let confirmationID = SSHProfileActionConfirmation.commandID(
      actionID: snapshot.actionID,
      profileID: snapshot.profileID,
      revision: snapshot.expectedRevision,
      draft: snapshot.draft)
    lock.withLock {
      pending = Pending(
        request: request,
        snapshot: snapshot,
        confirmationID: confirmationID)
    }
    return .requiresConfirmation(
      ActionConfirmationPrompt(
        id: confirmationID,
        title: "Confirm local command",
        message: "This profile can run a local command. Confirm this exact change.",
        destructive: false))
  }

  public func confirm(
    snapshot: SSHCredentialSaveAuthorizationSnapshot,
    confirmationID: ActionConfirmationID
  ) -> Request? {
    lock.withLock {
      guard let pending else { return nil }
      self.pending = nil
      guard pending.snapshot == snapshot,
        pending.confirmationID == confirmationID
      else { return nil }
      return pending.request
    }
  }

  public func invalidate() {
    lock.withLock { pending = nil }
  }
}
