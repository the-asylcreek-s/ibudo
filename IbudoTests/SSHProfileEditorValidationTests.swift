import Foundation
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class SSHProfileEditorValidationTests: XCTestCase {
  func testFormLeavesPortUnset() {
    XCTAssertEqual(SSHProfileEditorForm().port, "")
  }

  func testEditorAllowsMissingUsernameAndPort() throws {
    var form = SSHProfileEditorForm()
    form.displayName = "Production"
    form.address = "prod.example"

    XCTAssertNil(try form.validatedDraft().username)
    XCTAssertNil(try form.validatedDraft().port)
    form.port = "0"
    XCTAssertThrowsError(try form.validatedDraft()) { error in
      XCTAssertEqual(error as? SSHProfileValidationError, .invalidPort)
    }
  }

  func testEditorClearsExistingUsername() throws {
    let draft = try SSHProfileEditableDraft(
      displayName: "Production",
      address: "prod.example",
      username: "deploy")
    var form = SSHProfileEditorForm(draft: draft)

    form.username = ""

    XCTAssertNil(try form.validatedDraft().username)
  }

  func testEditorAndRecoveryPreserveUnsetPort() throws {
    let draft = try SSHProfileEditableDraft(displayName: "Alias", address: "ibudo-test-alias")
    XCTAssertNil(try SSHProfileEditorForm(draft: draft).validatedDraft().port)
    let profile = try draft.makeProfile(createdAt: .now, updatedAt: .now)
    XCTAssertNil(try SSHProfileEditorForm(profile: profile).validatedDraft().port)
    let recovery = try SSHProfileRecoveryEditorValues(
      displayName: "Alias", address: "ibudo-test-alias")
    XCTAssertNil(try SSHProfileEditorForm(recoveryValues: recovery).validatedDraft().port)
  }

  func testEditorRoundTripsResolvedOptionsThroughOrdinaryEdit() throws {
    let draft = try SSHProfileEditableDraft(
      displayName: "Coder", address: "main.workspace.owner.coder",
      username: "coder", port: 22,
      proxyCommand: #"/usr/bin/coder ssh --stdio %h"#,
      connectTimeout: 0,
      strictHostKeyChecking: .yes,
      userKnownHostsFile: "/tmp/known hosts",
      logLevel: .error)
    var form = SSHProfileEditorForm(draft: draft)
    XCTAssertEqual(try form.validatedDraft(), draft)
    form.displayName = "Renamed"
    let edited = try form.validatedDraft()
    XCTAssertEqual(edited.proxyCommand, draft.proxyCommand)
    XCTAssertEqual(edited.connectTimeout, 0)
    XCTAssertEqual(edited.strictHostKeyChecking, .yes)
    XCTAssertEqual(edited.userKnownHostsFile, "/tmp/known hosts")
    XCTAssertEqual(edited.logLevel, .error)
    let profile = try edited.makeProfile(createdAt: .now, updatedAt: .now)
    XCTAssertEqual(try SSHProfileEditorForm(profile: profile).validatedDraft(), edited)
  }

  func testRecoveryEditorRetainsSupportedOptions() throws {
    let values = try SSHProfileRecoveryEditorValues(
      displayName: "Recovered", address: "host", port: 22,
      proxyCommand: "coder ssh --stdio %h", connectTimeout: 0,
      strictHostKeyChecking: .acceptNew,
      userKnownHostsFile: "~/.ssh/known_hosts", logLevel: .debug2)
    let recovered = try SSHProfileEditorForm(recoveryValues: values).validatedDraft()
    XCTAssertEqual(recovered.proxyCommand, values.proxyCommand)
    XCTAssertEqual(recovered.connectTimeout, values.connectTimeout)
    XCTAssertEqual(recovered.strictHostKeyChecking, values.strictHostKeyChecking)
    XCTAssertEqual(recovered.userKnownHostsFile, values.userKnownHostsFile)
    XCTAssertEqual(recovered.logLevel, values.logLevel)
  }

  func testEditorBoundsTimeoutAndCommand() throws {
    var form = SSHProfileEditorForm(displayName: "One", address: "host")
    form.connectTimeout = "3601"
    XCTAssertThrowsError(try form.validatedDraft())
    form.connectTimeout = ""
    form.proxyCommand = String(repeating: "x", count: SSHProfileLimits.maxProxyCommandLength + 1)
    XCTAssertThrowsError(try form.validatedDraft())
  }

  func testEditorRejectsMalformedUsername() {
    var form = SSHProfileEditorForm()
    form.displayName = "Production"
    form.address = "prod.example"
    form.username = " deploy "

    XCTAssertThrowsError(try form.validatedDraft()) { error in
      XCTAssertEqual(error as? SSHProfileValidationError, .invalidUsername)
    }
  }

  func testEditStateCarriesSQLiteConfiguredProjectionIntoDedicatedSaveRequest() throws {
    let profileID = UUID()
    let draft = try SSHProfileEditableDraft(
      displayName: "Production",
      address: "prod.example",
      username: "deploy")
    let state = SSHProfileEditorState(
      operation: .edit(
        profileID: profileID,
        expectedRevision: try SSHProfileRevision(4),
        sourceProvenance: nil),
      draft: draft,
      configuredCredentials: [.loginPassword: .configured])

    let request = try XCTUnwrap(state.credentialSaveRequest())

    XCTAssertEqual(state.configuredCredentials, [.loginPassword: .configured])
    XCTAssertEqual(request.authorizationSnapshot.profileID, profileID)
    XCTAssertEqual(request.authorizationSnapshot.expectedRevision, try SSHProfileRevision(4))
    XCTAssertEqual(request.authorizationSnapshot.draft, try state.form.validatedDraft())
    XCTAssertEqual(request.credentials.mutations.map(\.purpose), [.loginPassword])
    XCTAssertEqual(request.credentials.mutations.map(\.changeIntent), [.preserve])
    XCTAssertEqual(state.authorizationCurrentDraft, draft)
  }

  func testCredentialSaveAuthorizationSurvivesEditorStateInitialization() throws {
    let authorization = try makePendingCredentialAuthorization()
    let state = SSHProfilesPanelState(editor: authorization.editor)
    state.configureCredentialSaveAuthorizationInvalidation(authorization.bridge.invalidate)

    XCTAssertNotNil(state.editor)
    XCTAssertEqual(
      authorization.bridge.confirm(
        snapshot: authorization.request.authorizationSnapshot,
        confirmationID: authorization.prompt.id),
      authorization.request)
  }

  func testEditorFormMutationInvalidatesPendingCredentialSaveAuthorization() throws {
    let authorization = try makePendingCredentialAuthorization()
    let state = SSHProfilesPanelState(editor: authorization.editor)
    state.configureCredentialSaveAuthorizationInvalidation(authorization.bridge.invalidate)
    state.requireCredentialSaveConfirmation(
      snapshot: authorization.request.authorizationSnapshot,
      prompt: authorization.prompt,
      submission: authorization.editor.submission)

    authorization.editor.form.displayName = "Changed"

    XCTAssertNil(state.pendingCredentialSaveConfirmation)
    XCTAssertNil(
      authorization.bridge.confirm(
        snapshot: authorization.request.authorizationSnapshot,
        confirmationID: authorization.prompt.id))
  }

  func testProgrammaticEditorDismissalInvalidatesPendingCredentialSaveAuthorization() throws {
    let authorization = try makePendingCredentialAuthorization()
    let state = SSHProfilesPanelState(editor: authorization.editor)
    state.configureCredentialSaveAuthorizationInvalidation(authorization.bridge.invalidate)

    state.dismissEditor()

    XCTAssertNil(
      authorization.bridge.confirm(
        snapshot: authorization.request.authorizationSnapshot,
        confirmationID: authorization.prompt.id))
  }

  func testEditorCancelInvalidatesPendingCredentialSaveAuthorization() throws {
    let authorization = try makePendingCredentialAuthorization()
    let state = SSHProfilesPanelState(editor: authorization.editor)
    state.configureCredentialSaveAuthorizationInvalidation(authorization.bridge.invalidate)

    state.cancelEditor()

    XCTAssertNil(
      authorization.bridge.confirm(
        snapshot: authorization.request.authorizationSnapshot,
        confirmationID: authorization.prompt.id))
  }

  func testEditorReplacementInvalidatesPendingCredentialSaveAuthorization() throws {
    let authorization = try makePendingCredentialAuthorization()
    let state = SSHProfilesPanelState(editor: authorization.editor)
    state.configureCredentialSaveAuthorizationInvalidation(authorization.bridge.invalidate)

    state.present(.create, matching: nil)

    XCTAssertNil(
      authorization.bridge.confirm(
        snapshot: authorization.request.authorizationSnapshot,
        confirmationID: authorization.prompt.id))
  }

  func testArrayEditorsDoNotBindFieldsToTransientIndices() throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let source = try String(
      contentsOf: repositoryRoot.appendingPathComponent(
        "IbudoAppShell/SSH/SSHProfileEditorView.swift"
      ),
      encoding: .utf8
    )

    for unsafePattern in [
      "ForEach(editor.form.setEnv.indices",
      "ForEach(values.wrappedValue.indices",
      "editor.form.setEnv[index]",
      "values.wrappedValue[index]",
    ] {
      XCTAssertFalse(source.contains(unsafePattern), unsafePattern)
    }
  }

  func testArrayEditorRemovalDoesNotReadElementBindingsDuringMutation() throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let source = try String(
      contentsOf: repositoryRoot.appendingPathComponent(
        "IbudoAppShell/SSH/SSHProfileEditorView.swift"
      ),
      encoding: .utf8
    )

    XCTAssertFalse(source.contains("removeAll { $0.id == environment.id }"))
    XCTAssertFalse(source.contains("removeAll { $0.id == value.id }"))
  }

  private func makePendingCredentialAuthorization() throws -> (
    editor: SSHProfileEditorState,
    request: SSHProfileEditorCredentialSaveRequest,
    bridge: SSHCredentialSaveAuthorizationBridge<SSHProfileEditorCredentialSaveRequest>,
    prompt: ActionConfirmationPrompt
  ) {
    let draft = try SSHProfileEditableDraft(
      displayName: "Command",
      address: "command.example",
      username: "deploy",
      permitLocalCommand: .yes,
      localCommand: "printf authorized")
    let editor = SSHProfileEditorState(operation: .create, draft: draft)
    let request = try XCTUnwrap(editor.credentialSaveRequest())
    let bridge = SSHCredentialSaveAuthorizationBridge<SSHProfileEditorCredentialSaveRequest>(
      snapshot: \.authorizationSnapshot)
    guard
      case .requiresConfirmation(let prompt) = bridge.begin(
        request: request,
        currentDraft: nil)
    else {
      XCTFail("Expected LocalCommand confirmation")
      throw CocoaError(.coderInvalidValue)
    }
    return (editor, request, bridge, prompt)
  }
}
