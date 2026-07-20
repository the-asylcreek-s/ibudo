import Foundation
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class SSHProfileEditorValidationTests: XCTestCase {
  func testFormDefaultsPortTo22() {
    XCTAssertEqual(SSHProfileEditorForm().port, "22")
  }

  func testEditorAllowsMissingUsernameAndRequiresPort() throws {
    var form = SSHProfileEditorForm()
    form.displayName = "Production"
    form.address = "prod.example"

    XCTAssertNil(try form.validatedDraft().username)

    form.port = ""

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
