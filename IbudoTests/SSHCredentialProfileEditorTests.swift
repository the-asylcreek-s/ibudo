import AppKit
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class SSHCredentialProfileEditorTests: XCTestCase {
  func testCreateBuildsOnlyPopulatedCredentialMutations() throws {
    let state = SSHProfileEditorState(operation: .create, form: Self.validForm())
    let credentials = try XCTUnwrap(state.credentials)

    credentials.loginPassword = "login-secret"
    credentials.administratorPassword = "administrator-secret"

    let request = try XCTUnwrap(state.credentialSaveRequest())
    XCTAssertEqual(
      request.credentials.mutations.map(\.purpose),
      [.loginPassword, .administratorPassword])
    XCTAssertEqual(request.credentials.mutations.map(\.changeIntent), [.create, .create])
    XCTAssertFalse(request.administratorUsesLogin)
    XCTAssertEqual(
      SSHCredentialProfileEditorState.fixedProtectionExplanation,
      "System authentication required when used")
  }

  func testCreateWithEveryCredentialBlankRemainsCredentialFree() throws {
    let state = SSHProfileEditorState(operation: .create, form: Self.validForm())

    let request = try XCTUnwrap(state.credentialSaveRequest())

    XCTAssertTrue(request.credentials.mutations.isEmpty)
    XCTAssertFalse(request.administratorUsesLogin)
  }

  func testEditProjectsConfiguredAndBlankPreservesWithoutLoadingValues() throws {
    let state = SSHProfileEditorState(
      operation: .edit(
        profileID: UUID(),
        expectedRevision: try SSHProfileRevision(4),
        sourceProvenance: nil),
      form: Self.validForm(),
      configuredCredentials: [
        .loginPassword: .configured,
        .privateKeyPassphrase: .configured,
      ])
    let credentials = try XCTUnwrap(state.credentials)

    XCTAssertEqual(credentials.presentation(for: .loginPassword).status, "Configured")
    XCTAssertEqual(credentials.loginPassword, "")
    XCTAssertEqual(credentials.privateKeyPassphrase, "")

    credentials.privateKeyPassphrase = "replacement-secret"
    let request = try XCTUnwrap(state.credentialSaveRequest())
    XCTAssertEqual(
      request.credentials.mutations.map(\.purpose),
      [.loginPassword, .privateKeyPassphrase])
    XCTAssertEqual(
      request.credentials.mutations.map(\.changeIntent),
      [.preserve, .replace])
  }

  func testAdministratorReuseRequiresLoginAndUnsharingRequiresNewValue() throws {
    let shared = SSHProfileEditorState(
      operation: .edit(
        profileID: UUID(),
        expectedRevision: try SSHProfileRevision(8),
        sourceProvenance: nil),
      form: Self.validForm(),
      configuredCredentials: [
        .loginPassword: .configured,
        .administratorPassword: .configured,
      ],
      administratorUsesLogin: true)
    let credentials = try XCTUnwrap(shared.credentials)

    XCTAssertTrue(credentials.canUseLoginForAdministrator)
    XCTAssertTrue(credentials.administratorUsesLogin)
    XCTAssertTrue(credentials.isAdministratorInputDisabled)

    credentials.administratorUsesLogin = false
    XCTAssertFalse(shared.isValid)
    XCTAssertEqual(
      credentials.presentation(for: .administratorPassword).validationMessage,
      "Enter a new administrator password to stop using the login password.")

    credentials.administratorPassword = "new-administrator-secret"
    XCTAssertTrue(shared.isValid)
    let request = try XCTUnwrap(shared.credentialSaveRequest())
    XCTAssertFalse(request.administratorUsesLogin)
    XCTAssertEqual(
      request.credentials.mutations.first { $0.purpose == .administratorPassword }?.changeIntent,
      .replace)
  }

  func testAuthoritativeSharedRebaseRequiresValueWhenSharingIsStagedOff() {
    let credentials = SSHCredentialProfileEditorState(
      configuredCredentials: [
        .loginPassword: .configured,
        .administratorPassword: .configured,
      ])

    credentials.rebase(
      configuredPurposes: [.loginPassword, .administratorPassword],
      administratorUsesLogin: true)
    credentials.administratorUsesLogin = false

    XCTAssertFalse(credentials.isValid)
    XCTAssertEqual(
      credentials.presentation(for: .administratorPassword).validationMessage,
      "Enter a new administrator password to stop using the login password.")
  }

  func testAuthoritativeIndependentRebaseAcceptsConfiguredAdministratorWithoutNewValue() {
    let credentials = SSHCredentialProfileEditorState(
      configuredCredentials: [
        .loginPassword: .configured,
        .administratorPassword: .configured,
      ],
      administratorUsesLogin: true)

    credentials.rebase(
      configuredPurposes: [.loginPassword, .administratorPassword],
      administratorUsesLogin: false)

    XCTAssertTrue(credentials.isValid)
    XCTAssertNil(credentials.presentation(for: .administratorPassword).validationMessage)
  }

  func testReuseCanBeEnabledForNewLoginAndDisablesAdministratorInput() throws {
    let state = SSHProfileEditorState(operation: .create, form: Self.validForm())
    let credentials = try XCTUnwrap(state.credentials)

    XCTAssertFalse(credentials.canUseLoginForAdministrator)
    credentials.loginPassword = "login-secret"
    XCTAssertTrue(credentials.canUseLoginForAdministrator)
    credentials.administratorUsesLogin = true

    XCTAssertTrue(credentials.isAdministratorInputDisabled)
    let request = try XCTUnwrap(state.credentialSaveRequest())
    XCTAssertTrue(request.administratorUsesLogin)
    XCTAssertEqual(
      request.credentials.mutations.map(\.purpose),
      [.loginPassword, .administratorPassword])
  }

  func testMixedResultClearsSuccessfulAndCancelledDraftsAndRetainsAffectedFailures() throws {
    let state = SSHProfileEditorState(operation: .create, form: Self.validForm())
    let credentials = try XCTUnwrap(state.credentials)
    credentials.loginPassword = "saved-secret"
    credentials.privateKeyPassphrase = "cancelled-secret"
    credentials.administratorPassword = "denied-secret"
    let result = try SSHCredentialCoordinationResult(
      outcome: .authenticationDenied,
      profileLinksCommitted: true,
      touchedPurposes: SSHCredentialPurpose.allCases,
      purposeOutcomes: [
        SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: .saved),
        SSHCredentialPurposeOutcome(purpose: .privateKeyPassphrase, outcome: .cancelled),
        SSHCredentialPurposeOutcome(
          purpose: .administratorPassword,
          outcome: .authenticationDenied),
      ])

    state.consumeCredentialResult(result)

    XCTAssertEqual(credentials.loginPassword, "")
    XCTAssertEqual(credentials.privateKeyPassphrase, "")
    XCTAssertEqual(credentials.administratorPassword, "denied-secret")
    XCTAssertEqual(credentials.presentation(for: .loginPassword).status, "Configured")
    XCTAssertEqual(
      credentials.presentation(for: .privateKeyPassphrase).resultMessage,
      "Cancelled")
    XCTAssertEqual(
      credentials.presentation(for: .administratorPassword).resultMessage,
      "System authentication denied")
    XCTAssertFalse(credentials.accessibilityPresentation.contains("denied-secret"))
  }

  func testTwoPurposePartialResultRetainsOnlyLockedDraft() throws {
    let state = SSHProfileEditorState(operation: .create, form: Self.validForm())
    let credentials = try XCTUnwrap(state.credentials)
    credentials.loginPassword = "saved-secret"
    credentials.privateKeyPassphrase = "locked-secret"
    let result = try SSHCredentialCoordinationResult(
      outcome: .keychainLocked,
      profileLinksCommitted: true,
      touchedPurposes: [.loginPassword, .privateKeyPassphrase],
      purposeOutcomes: [
        SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: .saved),
        SSHCredentialPurposeOutcome(
          purpose: .privateKeyPassphrase,
          outcome: .keychainLocked),
      ])

    state.consumeCredentialResult(result)

    XCTAssertEqual(credentials.loginPassword, "")
    XCTAssertEqual(credentials.privateKeyPassphrase, "locked-secret")
    XCTAssertEqual(
      credentials.presentation(for: .privateKeyPassphrase).resultMessage,
      "Keychain unavailable")
  }

  func testUncommittedNewCredentialSaveFailureRetainsDraftAndConfiguredRemainsFalse() throws {
    let state = SSHProfileEditorState(operation: .create, form: Self.validForm())
    let credentials = try XCTUnwrap(state.credentials)
    credentials.loginPassword = "retry-secret"
    let result = try SSHCredentialCoordinationResult(
      outcome: .profileSaveFailed,
      profileLinksCommitted: false,
      cleanupOutcome: .saved,
      touchedPurposes: [.loginPassword],
      purposeOutcomes: [
        SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: .profileSaveFailed)
      ])

    state.consumeCredentialResult(result)

    XCTAssertEqual(credentials.loginPassword, "retry-secret")
    XCTAssertNil(credentials.presentation(for: .loginPassword).status)
    XCTAssertEqual(
      credentials.presentation(for: .loginPassword).resultMessage,
      "Profile save failed")
  }

  func testCancelClearsEveryTransientCredentialDraft() throws {
    let editor = SSHProfileEditorState(operation: .create, form: Self.validForm())
    let credentials = try XCTUnwrap(editor.credentials)
    credentials.loginPassword = "login-secret"
    credentials.privateKeyPassphrase = "key-secret"
    credentials.administratorPassword = "administrator-secret"
    let panel = SSHProfilesPanelState(editor: editor)

    panel.cancelEditor()

    XCTAssertNil(panel.editor)
    XCTAssertEqual(credentials.loginPassword, "")
    XCTAssertEqual(credentials.privateKeyPassphrase, "")
    XCTAssertEqual(credentials.administratorPassword, "")
  }

  func testPendingCredentialSaveDisablesCancelAndRefusesProgrammaticDismissal() async throws {
    let editor = SSHProfileEditorState(operation: .create, form: Self.validForm())
    let panel = SSHProfilesPanelState(editor: editor)
    let request = try XCTUnwrap(editor.credentialSaveRequest())
    var continuation: CheckedContinuation<SSHProfileEditorCredentialSaveResult, Never>?
    let save = Task {
      await panel.performCredentialSave(request, submission: editor.submission) { _ in
        await withCheckedContinuation { continuation = $0 }
      }
    }
    await Task.yield()

    XCTAssertTrue(panel.mutationPending)
    XCTAssertFalse(panel.canCancelEditor)
    XCTAssertTrue(panel.isEditorInteractiveDismissDisabled)
    panel.cancelEditor()
    XCTAssertTrue(panel.editor === editor)
    panel.dismissEditor()
    XCTAssertTrue(panel.editor === editor)

    continuation?.resume(
      returning: SSHProfileEditorCredentialSaveResult(
        coordinationResult: try SSHCredentialCoordinationResult(
          outcome: .failed,
          profileLinksCommitted: false,
          touchedPurposes: [],
          purposeOutcomes: []),
        authoritativeProfile: nil))
    await save.value

    XCTAssertNotNil(panel.failureMessage)
    XCTAssertTrue(panel.canCancelEditor)
    XCTAssertFalse(panel.isEditorInteractiveDismissDisabled)
    XCTAssertFalse(SSHProfileEditorView.interactiveDismissDisabled(saveDisabled: false))
    panel.dismissEditor()
    XCTAssertNil(panel.editor)
  }

  func testRecoveryEditorDoesNotExposeCredentialControls() throws {
    let editor = SSHProfileEditorState(
      operation: .recovery(
        profileID: UUID(),
        token: try SSHProfileRecoveryToken(encodedValue: String(repeating: "a", count: 64)),
        fieldMarkers: [],
        sourceProvenance: nil),
      form: Self.validForm())

    XCTAssertNil(editor.credentials)
    XCTAssertNil(try editor.credentialSaveRequest())
  }

  func testEveryBoundedOutcomeUsesNonSecretApprovedPresentation() throws {
    let expectedMessages: [SSHCredentialOutcome: String] = [
      .saved: "Saved",
      .preserved: "Preserved",
      .cancelled: "Cancelled",
      .authenticationDenied: "System authentication denied",
      .keychainLocked: "Keychain unavailable",
      .itemMissing: "Saved credential missing",
      .staleProfile: "Profile changed",
      .profileSaveFailed: "Profile save failed",
      .keychainCleanupFailed: "Cleanup could not finish",
      .failed: "Credential operation failed",
    ]

    for outcome in SSHCredentialOutcome.allCases {
      let credentials = SSHCredentialProfileEditorState()
      credentials.loginPassword = "outcome-secret-sentinel"
      let result = try SSHCredentialCoordinationResult(
        outcome: outcome,
        profileLinksCommitted: outcome == .saved || outcome == .preserved,
        touchedPurposes: [.loginPassword],
        purposeOutcomes: [
          SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: outcome)
        ])

      credentials.consume(result)

      XCTAssertEqual(
        credentials.presentation(for: .loginPassword).resultMessage,
        expectedMessages[outcome])
      XCTAssertFalse(credentials.accessibilityPresentation.contains("outcome-secret-sentinel"))
    }
  }

  func testHostedSecureFieldsDoNotPublishSecretAccessibilityValues() throws {
    let editor = SSHProfileEditorState(operation: .create, form: Self.validForm())
    let credentials = try XCTUnwrap(editor.credentials)
    let sentinel = "credential-accessibility-sentinel"
    credentials.loginPassword = sentinel
    let host = NSHostingView(
      rootView: SSHCredentialProfileEditorView(state: credentials))
    host.frame = NSRect(x: 0, y: 0, width: 480, height: 400)
    host.layoutSubtreeIfNeeded()

    XCTAssertFalse(Self.accessibilityText(in: host).contains(sentinel))
  }

  func testEditorUsesNeutralCredentialsHeading() {
    XCTAssertEqual(SSHCredentialProfileEditorView.sectionHeading, "Credentials")
    XCTAssertNotEqual(SSHCredentialProfileEditorView.sectionHeading, "Saved credentials")
  }

  private static func validForm() -> SSHProfileEditorForm {
    SSHProfileEditorForm(
      displayName: "Production",
      address: "server.example",
      username: "deploy")
  }

  private static func accessibilityText(in view: NSView) -> String {
    let own = [
      view.accessibilityLabel(),
      view.accessibilityHelp(),
      view.accessibilityIdentifier(),
      view.accessibilityValue() as? String,
    ]
    .compactMap { $0 }
    .joined(separator: " ")
    return ([own] + view.subviews.map(accessibilityText(in:))).joined(separator: " ")
  }
}
