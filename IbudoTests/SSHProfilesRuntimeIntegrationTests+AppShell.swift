import Foundation
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
extension SSHProfilesRuntimeIntegrationTests {
  func testPanelConnectUsesRegisteredAsyncActionDispatcher() async throws {
    let profile = try Self.profile(name: "Panel Connect")
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: { [.valid(profile)] })
    let reader = SSHProfilesMutableProfileReader(.valid(profile))
    let runtime = try Self.runtime(
      profileRuntime: profileRuntime,
      profileRead: reader.read
    )
    await profileRuntime.waitForPendingLoadForTesting()
    let state = SSHProfilesPanelState()
    let request = SSHProfilesPanelActionRequests.connect(profile.id)
    let context = runtime.currentActionContext(focusedWindowID: "window-1")

    try await state.dispatchAsync(request, context: context) { request, context, confirmation in
      try await runtime.actionDispatcher.dispatchAsync(
        request,
        context: context,
        confirmation: confirmation
      )
    }

    XCTAssertNil(state.failureMessage)
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.last?.sshTerminalContext?.launchIdentity,
      try SSHPaneLaunchIdentity(profile: profile)
    )
  }

  func testPanelModelKeepsLoadingFailureEmptyAndNoResultsDistinct() throws {
    let profile = try Self.profile(name: "Production")
    var state = SSHProfilesPanelState()

    XCTAssertEqual(
      SSHProfilesPanelModel(snapshot: .initialLoading, projection: nil, state: state).content,
      .loading
    )
    XCTAssertEqual(
      SSHProfilesPanelModel(
        snapshot: .refreshFailed(failure: .loadFailed, lastSafeSnapshot: nil),
        projection: nil,
        state: state
      ).content,
      .refreshFailed(hasLastSafeRows: false)
    )

    let empty = SSHProfilesLoadedSnapshot(validProfiles: [], invalidProfiles: [])
    XCTAssertEqual(
      SSHProfilesPanelModel(
        snapshot: .loaded(empty),
        projection: SSHProfilesPanelProjection.make(loadedSnapshot: empty),
        state: state
      ).content,
      .empty
    )

    state.query = "missing"
    let loaded = SSHProfilesLoadedSnapshot(validProfiles: [profile], invalidProfiles: [])
    XCTAssertEqual(
      SSHProfilesPanelModel(
        snapshot: .loaded(loaded),
        projection: SSHProfilesPanelProjection.make(loadedSnapshot: loaded),
        state: state
      ).content,
      .noResults
    )
  }

  func testSSHSidebarEntrypointDispatchesRuntimeToggle() {
    var requests: [ActionRequest] = []

    SSHSidebarEntrypoint().toggle { request in
      requests.append(request)
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    }

    XCTAssertEqual(requests, [ActionRequest(id: "workspace_tab.toggle_ssh_sidebar")])
  }

  func testPanelActionsBuildOnlyTypedActionRequests() throws {
    let profile = try Self.profile(name: "Production")

    XCTAssertEqual(
      SSHProfilesPanelActionRequests.connect(profile.id),
      ActionRequest(
        id: "ssh.connect_profile",
        payload: ["profile_id": .string(profile.id.uuidString)]
      )
    )
    XCTAssertEqual(
      SSHProfilesPanelActionRequests.favorite(profile, isFavorite: true),
      ActionRequest(
        id: "ssh.set_profile_favorite",
        payload: [
          "profile_id": .string(profile.id.uuidString),
          "expected_revision": .string("1"),
          "is_favorite": .bool(true),
        ]
      )
    )
    XCTAssertEqual(
      SSHProfilesPanelActionRequests.duplicate(profile),
      ActionRequest(
        id: "ssh.duplicate_profile",
        payload: [
          "profile_id": .string(profile.id.uuidString),
          "expected_revision": .string("1"),
        ]
      )
    )
    XCTAssertEqual(
      SSHProfilesPanelActionRequests.delete(profile),
      ActionRequest(
        id: "ssh.delete_profile",
        payload: [
          "profile_id": .string(profile.id.uuidString),
          "expected_revision": .string("1"),
        ]
      )
    )
  }

  func testEditorBuildsExactCreateUpdateAndRecoveryRequests() throws {
    let profile = try Self.profile(name: "Production")
    let draft = try SSHProfileEditableDraft(
      displayName: "Edited",
      address: "edited.example.com",
      username: "deploy",
      identityFilePaths: ["~/.ssh/id_ed25519"],
      tags: ["prod"],
      identitiesOnly: .yes,
      addKeysToAgent: .confirm,
      setEnv: [try SSHEnvironmentAssignment(name: "TERM", value: "xterm")],
      permitLocalCommand: .yes,
      localCommand: "notify-send ready"
    )
    let create = SSHProfileEditorState(operation: .create, draft: draft)
    let update = SSHProfileEditorState(
      operation: .edit(
        profileID: profile.id,
        expectedRevision: try SSHProfileRevision(profile.profileRevision),
        sourceProvenance: nil
      ),
      draft: draft
    )
    let token = try SSHProfileRecoveryToken(encodedValue: "AQID")
    let recovery = SSHProfileEditorState(
      operation: .recovery(
        profileID: profile.id,
        token: token,
        fieldMarkers: [],
        sourceProvenance: nil
      ),
      draft: draft
    )

    XCTAssertEqual(try create.actionRequest().id, "ssh.create_profile")
    XCTAssertEqual(
      try update.actionRequest().payload["expected_revision"],
      .string(String(profile.profileRevision))
    )
    XCTAssertEqual(
      try recovery.actionRequest().payload["recovery_token"],
      .string(token.encodedValue)
    )
  }

  func testDynamicConfirmationPreservesEditorUntilConfirmedSaveSucceeds() throws {
    let draft = try SSHProfileEditableDraft(
      displayName: "Command",
      address: "command.example.com",
      username: "deploy",
      permitLocalCommand: .yes,
      localCommand: "echo ready"
    )
    let editor = SSHProfileEditorState(operation: .create, draft: draft)
    let state = SSHProfilesPanelState()
    state.editor = editor
    let prompt = ActionConfirmationPrompt(
      id: "exact-command",
      title: "Confirm local command",
      message: "Confirm this exact change.",
      destructive: false
    )
    var confirmations: [ActionDispatchConfirmation] = []

    state.dispatch(try editor.actionRequest(), context: ActionContextSnapshot()) {
      _, _, confirmation in
      confirmations.append(confirmation)
      if confirmation == .none { return .requiresConfirmation(prompt) }
      return .succeeded(ActionDispatchReceipt(actionID: "ssh.create_profile"))
    }

    XCTAssertNotNil(state.editor)
    XCTAssertEqual(state.pendingConfirmation?.prompt, prompt)

    state.confirmPending(context: ActionContextSnapshot()) { _, _, confirmation in
      confirmations.append(confirmation)
      return .succeeded(ActionDispatchReceipt(actionID: "ssh.create_profile"))
    }

    XCTAssertEqual(confirmations, [.none, .confirmed(prompt.id)])
    XCTAssertNil(state.pendingConfirmation)
    XCTAssertNil(state.editor)
  }

  func testCancelledCreateConfirmationCanRetryOnceWithoutReplayMutation() async throws {
    let draft = try SSHProfileEditableDraft(
      displayName: "Command",
      address: "command.example.com",
      username: "deploy",
      permitLocalCommand: .yes,
      localCommand: "echo ready"
    )
    let editor = SSHProfileEditorState(operation: .create, draft: draft)
    let recorder = try SSHProfilesConfirmationMutationRecorder(profile: Self.profile())
    let dispatcher = try Self.confirmationDispatcher(recorder: recorder)
    let state = SSHProfilesPanelState(editor: editor)
    let request = try editor.actionRequest()

    try await state.dispatchAsync(request, context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }
    let cancelledPrompt = try XCTUnwrap(state.pendingConfirmation?.prompt)
    state.cancelConfirmation()
    try await state.dispatchAsync(request, context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }
    let retryPrompt = try XCTUnwrap(state.pendingConfirmation?.prompt)
    XCTAssertEqual(retryPrompt.id, cancelledPrompt.id)

    try await state.confirmPendingAsync(context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }
    XCTAssertEqual(recorder.createCount, 1)
    let replay = try await dispatcher.dispatchAsync(
      request,
      context: .init(),
      confirmation: .confirmed(retryPrompt.id)
    )
    XCTAssertEqual(replay.failureCode, "ssh_invalid_profile_confirmation")
    XCTAssertEqual(recorder.createCount, 1)
  }

  func testCancelledDuplicateConfirmationCanRetryOnceWithoutReplayMutation() async throws {
    let profile = try SSHProfile(
      displayName: "Command",
      address: "command.example.com",
      supportedOptions: try SSHProfileOptions(
        permitLocalCommand: .yes,
        localCommand: "echo ready"
      ),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
    let recorder = try SSHProfilesConfirmationMutationRecorder(profile: profile)
    let dispatcher = try Self.confirmationDispatcher(recorder: recorder)
    let state = SSHProfilesPanelState()
    let request = SSHProfilesPanelActionRequests.duplicate(profile)

    try await state.dispatchAsync(request, context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }
    let cancelledPrompt = try XCTUnwrap(state.pendingConfirmation?.prompt)
    state.cancelConfirmation()
    try await state.dispatchAsync(request, context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }
    let retryPrompt = try XCTUnwrap(state.pendingConfirmation?.prompt)
    XCTAssertEqual(retryPrompt.id, cancelledPrompt.id)

    try await state.confirmPendingAsync(context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }
    XCTAssertEqual(recorder.duplicateCount, 1)
    let replay = try await dispatcher.dispatchAsync(
      request,
      context: ActionContextSnapshot(),
      confirmation: ActionDispatchConfirmation.confirmed(retryPrompt.id)
    )
    XCTAssertEqual(replay.failureCode, "ssh_invalid_profile_confirmation")
    XCTAssertEqual(recorder.duplicateCount, 1)
  }

  func testPanelFailureRetainsExactRequestForRetryAndCanBeDismissed() {
    let request = ActionRequest(
      id: "ssh.connect_profile",
      payload: ["profile_id": .string(UUID().uuidString)]
    )
    let state = SSHProfilesPanelState()

    state.dispatch(request, context: ActionContextSnapshot()) { _, _, _ in
      .failed(
        ActionDispatchFailure(
          message: "Connection could not be started.",
          diagnostic: ActionDispatchDiagnostic(
            actionID: request.id,
            domain: .ssh,
            severity: .error,
            recovery: .retryable,
            message: "Connection could not be started.",
            diagnosticCode: "test_failure"
          )
        ))
    }

    XCTAssertEqual(state.failureMessage, "Connection could not be started.")
    XCTAssertEqual(state.failedRequest, request)
    let retryablePresentation = SSHProfilesPanelActionFailurePresentation(state: state)
    XCTAssertEqual(retryablePresentation?.message, "Connection could not be started.")
    XCTAssertEqual(retryablePresentation?.offersRetry, true)

    var retriedRequests: [ActionRequest] = []
    state.retryFailure(context: ActionContextSnapshot()) { request, _, _ in
      retriedRequests.append(request)
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    }
    XCTAssertEqual(retriedRequests, [request])
    XCTAssertNil(state.failureMessage)
    XCTAssertNil(state.failedRequest)

    state.dispatch(request, context: ActionContextSnapshot()) { _, _, _ in
      .unavailable(ActionUnavailable(reason: "Profile is unavailable.", diagnosticCode: "test"))
    }
    let unavailablePresentation = SSHProfilesPanelActionFailurePresentation(state: state)
    XCTAssertEqual(unavailablePresentation?.message, "Profile is unavailable.")
    XCTAssertEqual(unavailablePresentation?.offersRetry, false)
    state.dismissFailure()
    XCTAssertNil(state.failureMessage)
    XCTAssertNil(state.failedRequest)
  }

  func testTerminalFavoriteFailuresDoNotRetainStaleOrMissingRequestsForRetry() {
    let request = ActionRequest(
      id: "ssh.set_profile_favorite",
      payload: [
        "profile_id": .string(UUID().uuidString),
        "expected_revision": .string("1"),
        "is_favorite": .bool(true),
      ]
    )
    let state = SSHProfilesPanelState()

    state.dispatch(request, context: ActionContextSnapshot()) { request, _, _ in
      .failed(
        ActionDispatchFailure(
          message: "SSH profile changed.",
          diagnostic: ActionDispatchDiagnostic(
            actionID: request.id,
            domain: .ssh,
            severity: .error,
            recovery: .needsUserAction,
            message: "SSH profile changed.",
            diagnosticCode: "ssh_profile_conflict"
          )
        )
      )
    }

    XCTAssertEqual(state.failureMessage, "SSH profile changed.")
    XCTAssertNil(state.failedRequest)
    let needsUserActionPresentation = SSHProfilesPanelActionFailurePresentation(state: state)
    XCTAssertEqual(needsUserActionPresentation?.message, "SSH profile changed.")
    XCTAssertEqual(needsUserActionPresentation?.offersRetry, false)

    state.dispatch(request, context: ActionContextSnapshot()) { request, _, _ in
      .failed(
        ActionDispatchFailure(
          message: "SSH profile is missing.",
          diagnostic: ActionDispatchDiagnostic(
            actionID: request.id,
            domain: .ssh,
            severity: .error,
            recovery: .needsUserAction,
            message: "SSH profile is missing.",
            diagnosticCode: "ssh_profile_missing"
          )
        )
      )
    }

    XCTAssertEqual(state.failureMessage, "SSH profile is missing.")
    XCTAssertNil(state.failedRequest)
    XCTAssertEqual(SSHProfilesPanelActionFailurePresentation(state: state)?.offersRetry, false)
  }

  func testConflictReloadPreservesDraftUntilLatestTypedPresentationReplacesRevision() throws {
    let profileID = UUID()
    let staleRevision = try SSHProfileRevision(1)
    let latestRevision = try SSHProfileRevision(2)
    let staleDraft = try SSHProfileEditableDraft(
      displayName: "Draft",
      address: "draft.example",
      username: "deploy"
    )
    let latestDraft = try SSHProfileEditableDraft(
      displayName: "Latest",
      address: "latest.example",
      username: "deploy"
    )
    let state = SSHProfilesPanelState()
    state.present(
      .edit(profileID: profileID, expectedRevision: staleRevision, draft: staleDraft),
      matching: nil
    )
    let staleRequest = try XCTUnwrap(state.editor?.actionRequest())
    let prompt = ActionConfirmationPrompt(
      id: "exact-conflict",
      title: "SSH profile changed",
      message: "Reload latest.",
      destructive: false
    )
    var requests: [ActionRequest] = []

    state.dispatch(staleRequest, context: ActionContextSnapshot()) { request, _, confirmation in
      requests.append(request)
      return confirmation == .none
        ? .requiresConfirmation(prompt)
        : .succeeded(ActionDispatchReceipt(actionID: request.id))
    }
    XCTAssertEqual(state.confirmationActionTitle, "Reload latest")

    state.confirmPending(context: ActionContextSnapshot()) { request, _, _ in
      requests.append(request)
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    }

    XCTAssertEqual(state.editor?.form.displayName, "Draft")
    XCTAssertEqual(
      requests.map(\.id), ["ssh.update_profile", "ssh.update_profile", "ssh.edit_profile"])
    state.present(
      .edit(profileID: profileID, expectedRevision: latestRevision, draft: latestDraft),
      matching: nil
    )
    XCTAssertEqual(state.editor?.form.displayName, "Latest")
    XCTAssertEqual(
      try state.editor?.actionRequest().payload["expected_revision"],
      .string("2")
    )
  }

  func testCollectionValidationAttributesIdentitySetEnvAndTagLimits() {
    let identityEditor = SSHProfileEditorState(
      operation: .create,
      form: SSHProfileEditorForm(
        displayName: "Identity",
        address: "identity.example",
        username: "deploy",
        identityFilePaths: Array(
          repeating: "~/.ssh/id", count: SSHProfileLimits.maxIdentityReferences + 1)
      )
    )
    let environmentEditor = SSHProfileEditorState(
      operation: .create,
      form: SSHProfileEditorForm(
        displayName: "Environment",
        address: "environment.example",
        username: "deploy",
        setEnv: Array(
          repeating: SSHProfileEnvironmentForm(name: "TERM", value: "xterm"),
          count: SSHProfileLimits.maxSetEnvEntries + 1
        )
      )
    )
    let tagsEditor = SSHProfileEditorState(
      operation: .create,
      form: SSHProfileEditorForm(
        displayName: "Tags",
        address: "tags.example",
        username: "deploy",
        tags: Array(repeating: "tag", count: SSHProfileLimits.maxTags + 1)
      )
    )

    XCTAssertEqual(Set(identityEditor.fieldErrors.keys), [.identityFilePaths])
    XCTAssertEqual(Set(environmentEditor.fieldErrors.keys), [.setEnv])
    XCTAssertEqual(Set(tagsEditor.fieldErrors.keys), [.tags])

    let identityValueEditor = SSHProfileEditorState(
      operation: .create,
      form: SSHProfileEditorForm(
        displayName: "Identity value",
        address: "identity-value.example",
        username: "deploy",
        identityFilePaths: [
          String(repeating: "i", count: SSHProfileLimits.maxIdentityPathLength + 1)
        ]
      )
    )
    let environmentValueEditor = SSHProfileEditorState(
      operation: .create,
      form: SSHProfileEditorForm(
        displayName: "Environment value",
        address: "environment-value.example",
        username: "deploy",
        setEnv: [
          SSHProfileEnvironmentForm(
            name: "TERM",
            value: String(repeating: "e", count: SSHProfileLimits.maxEnvironmentValueLength + 1)
          )
        ]
      )
    )
    let tagValueEditor = SSHProfileEditorState(
      operation: .create,
      form: SSHProfileEditorForm(
        displayName: "Tag value",
        address: "tag-value.example",
        username: "deploy",
        tags: [String(repeating: "t", count: SSHProfileLimits.maxTagLength + 1)]
      )
    )
    XCTAssertEqual(Set(identityValueEditor.fieldErrors.keys), [.identityFilePaths])
    XCTAssertEqual(Set(environmentValueEditor.fieldErrors.keys), [.setEnv])
    XCTAssertEqual(Set(tagValueEditor.fieldErrors.keys), [.tags])
  }

  func testOrderedEditorValuesMoveAndEncodedRequestPreservesOrder() throws {
    let editor = SSHProfileEditorState(
      operation: .create,
      form: SSHProfileEditorForm(
        displayName: "Ordered",
        address: "ordered.example",
        username: "deploy",
        identityFilePaths: ["first", "second"],
        tags: ["blue", "green"],
        setEnv: [
          SSHProfileEnvironmentForm(name: "FIRST", value: "1"),
          SSHProfileEnvironmentForm(name: "SECOND", value: "2"),
        ]
      )
    )

    editor.moveIdentityFilePath(at: 1, direction: .up)
    editor.moveTag(at: 0, direction: .down)
    editor.moveEnvironmentValue(at: 1, direction: .up)

    XCTAssertEqual(editor.form.identityFilePaths, ["second", "first"])
    XCTAssertEqual(editor.form.tags, ["green", "blue"])
    XCTAssertEqual(editor.form.setEnv.map(\.name), ["SECOND", "FIRST"])

    let request = try editor.actionRequest()
    guard case .string(let rawDraft)? = request.payload["draft"] else {
      return XCTFail("Expected encoded draft payload")
    }
    let json = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(rawDraft.utf8)) as? [String: Any]
    )
    let draft = try XCTUnwrap(json["draft"] as? [String: Any])
    XCTAssertEqual(draft["identity_file_paths"] as? [String], ["second", "first"])
    XCTAssertEqual(draft["tags"] as? [String], ["green", "blue"])
    XCTAssertEqual(
      (draft["set_env"] as? [[String: String]])?.compactMap { $0["name"] },
      ["SECOND", "FIRST"]
    )
  }

  func testSSHToggleUsesEachActionContextWhilePanelStateRemainsGlobal() async throws {
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: { [] })
    let runtime = try Self.runtime(profileRuntime: profileRuntime)
    await profileRuntime.waitForPendingLoadForTesting()
    let firstTabID = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTabID)
    _ = runtime.selectedWorkspaceTabStore.createTab()
    let secondTabID = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTabID)
    let state = SSHProfilesPanelState(
      query: "prod",
      favoritesOnly: true,
      selectedTags: ["edge"],
      selectedProfileID: UUID()
    )

    for tabID in [firstTabID, secondTabID] {
      let context = try XCTUnwrap(runtime.actionContext(tabID: tabID))
      XCTAssertEqual(
        runtime.actionDispatcher.dispatch(
          ActionRequest(id: "workspace_tab.toggle_ssh_sidebar"),
          context: context
        ),
        .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_ssh_sidebar"))
      )
    }

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "workspace_tab.select",
          payload: ["workspace_tab_id": .string(firstTabID.rawValue)]
        ),
        context: try XCTUnwrap(runtime.actionContext(tabID: secondTabID))
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select"))
    )
    let selectedFirst = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab)
    let firstPresentation = RightSidebarPresentationState(
      activeMode: selectedFirst.sidebarState.activeMode,
      isVisible: selectedFirst.sidebarState.isVisible
    )
    XCTAssertTrue(firstPresentation.rendersSSHPanel(activeMode: .ssh))
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "workspace_tab.select",
          payload: ["workspace_tab_id": .string(secondTabID.rawValue)]
        ),
        context: try XCTUnwrap(runtime.actionContext(tabID: firstTabID))
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select"))
    )
    let selectedSecond = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab)
    let secondPresentation = RightSidebarPresentationState(
      activeMode: selectedSecond.sidebarState.activeMode,
      isVisible: selectedSecond.sidebarState.isVisible
    )
    XCTAssertTrue(secondPresentation.rendersSSHPanel(activeMode: .ssh))

    let first = try XCTUnwrap(runtime.selectedWorkspaceTabStore.tabs.first { $0.id == firstTabID })
    let second = try XCTUnwrap(
      runtime.selectedWorkspaceTabStore.tabs.first { $0.id == secondTabID })
    XCTAssertEqual(first.sidebarState.activeMode, .ssh)
    XCTAssertTrue(first.sidebarState.isVisible)
    XCTAssertEqual(second.sidebarState.activeMode, .ssh)
    XCTAssertTrue(second.sidebarState.isVisible)
    XCTAssertTrue(
      RightSidebarPresentationState(activeMode: .ssh, isVisible: true)
        .rendersSSHPanel(activeMode: .ssh)
    )
    XCTAssertEqual(state.query, "prod")
    XCTAssertEqual(state.selectedTags, ["edge"])
    XCTAssertTrue(state.favoritesOnly)
    XCTAssertNotNil(state.selectedProfileID)
  }

  func testSSHToggleIsRegisteredAsSessionMutation() throws {
    let registry = try ActionRegistry.builtIns(
      workspaceTabActions: WorkspaceTabActionHandlers(
        create: { request, _, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
        select: { request, _, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
        rename: { request, _, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
        close: { request, _, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
        toggleSnippetsSidebarAvailability: { _, _ in .available },
        toggleSnippetsSidebar: { request, _, _ in
          .succeeded(ActionDispatchReceipt(actionID: request.id))
        },
        toggleFilesSidebarAvailability: { _, _ in .available },
        toggleFilesSidebar: { request, _, _ in
          .succeeded(ActionDispatchReceipt(actionID: request.id))
        },
        toggleGitSidebarAvailability: { _, _ in .available },
        toggleGitSidebar: { request, _, _ in
          .succeeded(ActionDispatchReceipt(actionID: request.id))
        },
        toggleSSHSidebarAvailability: { _, _ in .available },
        toggleSSHSidebar: { request, _, _ in
          .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
      )
    )

    let descriptor = try XCTUnwrap(registry.descriptor(for: "workspace_tab.toggle_ssh_sidebar"))
    XCTAssertEqual(descriptor.context, .workspaceTab)
    XCTAssertTrue(descriptor.sideEffects.contains(.mutatesSession))
    XCTAssertTrue(DurableSessionActionPolicy().contains("workspace_tab.toggle_ssh_sidebar"))
    XCTAssertTrue(
      RuntimePersistenceReconciliationPolicy.contains("workspace_tab.toggle_ssh_sidebar")
    )
  }

  func testSSHPanelUsesSharedHostWidthAndProductionSourceContract() throws {
    let sizing = AppShellRightSidebarSizing(maximumBudget: 900)
    XCTAssertEqual(sizing.minimumWidth, AppChromeStyle.rightSidebarMinimumWidth)
    XCTAssertEqual(sizing.idealWidth, AppChromeStyle.rightSidebarIdealWidth)
    XCTAssertEqual(
      sizing.maximumWidth,
      AppChromeStyle.rightSidebarMaximumWidth(maximumBudget: 900)
    )
    let sources = try Self.productionSSHPresentationSources()
    let forbidden = [
      "Keychain", "Test Connection", "Authenticated", "Trusted", "Online",
      "Ready", "stale-import", "Connected",
    ]
    let viewSources = sources.filter { $0.0.contains("View") }
    let modelSources = sources.filter { $0.0.contains("Models") }
    let fixedWidthPattern = #"\.frame\([^)]*(?:width|minWidth|idealWidth):"#
    let finiteMaximumWidthPattern = #"\.frame\([^)]*maxWidth:(?!\.infinity)"#

    XCTAssertTrue(
      modelSources.contains { $0.1.contains("SSHProfileEditorCredentialSaveRequest") }
    )
    for (path, source) in viewSources {
      for term in forbidden {
        XCTAssertFalse(source.localizedCaseInsensitiveContains(term), "\(path): \(term)")
      }
    }

    for (path, source) in sources {
      let compactSource = source.replacingOccurrences(
        of: #"\s+"#,
        with: "",
        options: .regularExpression
      )
      let layoutSource = compactSource.replacingOccurrences(
        of: ".frame(width:16,height:16)",
        with: ""
      )
      XCTAssertFalse(source.contains("SSHProfilesPanelViewContract"), path)
      XCTAssertNil(layoutSource.range(of: fixedWidthPattern, options: .regularExpression), path)
      XCTAssertNil(
        layoutSource.range(of: finiteMaximumWidthPattern, options: .regularExpression),
        path
      )
    }
  }

  func testTagPresentationKeepsDuplicateIdentityAndFullOverflowAccessibilityText() {
    let presentation = SSHProfileTagsPresentation(
      tags: ["production", "production", "edge", "database"]
    )

    XCTAssertEqual(presentation.visibleChips.map(\.id), [0, 1, 2])
    XCTAssertEqual(
      presentation.visibleChips.map(\.name),
      ["production", "production", "edge"]
    )
    XCTAssertEqual(presentation.overflowCount, 1)
    XCTAssertEqual(
      presentation.accessibilityText,
      "Tags: production, production, edge, database"
    )
  }

  func testPresentationIntentOpensCreateEditRecoveryAndDeleteOrReimportStates() throws {
    let sourceID = "/Users/example/.ssh/config"
    let provenance = try SSHProfileSourceProvenance(
      sourceID: sourceID,
      hostSelector: "host",
      declaration: try SSHSourceSpan(sourceID: sourceID, startLine: 1, endLine: 2),
      contributingSpans: [],
      importerVersion: 1
    )
    let profile = try SSHProfile(
      displayName: "Imported",
      address: "host.example.com",
      sourceProvenance: provenance,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
    let state = SSHProfilesPanelState()

    state.present(.create, matching: nil)
    XCTAssertNotNil(state.editor)
    XCTAssertNil(state.invalidProfileReview)

    let revision = try SSHProfileRevision(profile.profileRevision)
    let draft = try SSHProfileEditableDraft(
      displayName: profile.displayName,
      address: profile.address,
      username: "deploy"
    )
    state.present(
      .edit(profileID: profile.id, expectedRevision: revision, draft: draft),
      matching: profile
    )
    XCTAssertEqual(state.editor?.sourceProvenance, profile.sourceProvenance)

    let token = try SSHProfileRecoveryToken(encodedValue: "AQID")
    let marker = try SSHProfileRecoveryFieldMarker(
      field: .address,
      disposition: .unavailable,
      reasonCodes: [.emptyAddress]
    )
    let recovery = SSHProfileRecoveryEditorIntent(
      profileID: profile.id,
      token: token,
      values: try SSHProfileRecoveryEditorValues(
        displayName: "Recovered",
        address: nil,
        fieldMarkers: [marker]
      ),
      sourceProvenance: profile.sourceProvenance
    )
    state.present(.recovery(recovery), matching: nil)
    XCTAssertEqual(state.editor?.recoveryFieldMarkers, [marker])
    XCTAssertEqual(state.editor?.sourceProvenance, profile.sourceProvenance)
    XCTAssertEqual(state.editor?.form.displayName, "Recovered")
    XCTAssertEqual(state.editor?.form.address, "")

    let deletionToken = try SSHInvalidProfileDeletionToken(encodedValue: "BAUG")
    state.present(
      .deleteOrReimport(profileID: profile.id, invalidRowToken: deletionToken),
      matching: nil
    )
    XCTAssertNil(state.editor)
    XCTAssertEqual(
      state.invalidProfileReview,
      SSHInvalidProfileReview(profileID: profile.id, deletionToken: deletionToken)
    )
  }

  func testPresentationIntentStatePublishesExactLatestRequest() {
    let intent = SSHProfileActionPresentationState()

    XCTAssertEqual(intent.present(.create), .succeeded)

    XCTAssertEqual(intent.request, .create)
    intent.clear()
    XCTAssertNil(intent.request)
  }

  func testSSHPanelAndEditorViewTypesCompileInTheSharedHostModule() {
    XCTAssertNotNil(SSHProfilesPanelView.self)
    XCTAssertNotNil(SSHProfileEditorView.self)
  }

  private static func productionSSHPresentationSources() throws -> [(String, String)] {
    let names = [
      "SSHProfilesPanelView",
      "SSHProfileEditorView",
      "SSHProfilesPanelModels",
      "SSHProfileEditorModels",
    ]
    let bundle = Bundle(for: SSHProfilesRuntimeIntegrationTests.self)
    return try names.map { name in
      let url = try XCTUnwrap(
        bundle.url(forResource: name, withExtension: "swift", subdirectory: "SSHSourceContracts")
      )
      let source = try String(contentsOf: url, encoding: .utf8)
      return (url.lastPathComponent, source)
    }
  }

  private static func confirmationDispatcher(
    recorder: SSHProfilesConfirmationMutationRecorder
  ) throws -> ActionDispatcher {
    let profileActions = SSHProfileActionHandlers(
      readProfile: recorder.readProfile,
      readRecoveryIntent: { _ in .unavailable },
      readInvalidDeletionToken: { _ in .unavailable },
      createProfile: recorder.create,
      updateProfile: { _, _, _ in .unavailable },
      recoverProfile: { _, _, _ in .unavailable },
      duplicateProfile: recorder.duplicate,
      deleteProfile: { _, _ in .unavailable },
      deleteInvalidProfile: { _, _ in .unavailable },
      setFavorite: { _, _, _ in .unavailable },
      refresh: { .succeeded },
      present: { _ in .succeeded }
    )
    return ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        sshActions: SSHActionHandlers(
          profileActions: profileActions
        )
      )
    )
  }
}

private final class SSHProfilesConfirmationMutationRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private let profile: SSHProfile
  private var creates = 0
  private var duplicates = 0

  init(profile: SSHProfile) throws {
    self.profile = profile
  }

  var createCount: Int { lock.withLock { creates } }
  var duplicateCount: Int { lock.withLock { duplicates } }

  func readProfile(_ profileID: UUID) -> SSHProfileReadResult? {
    profile.id == profileID ? .valid(profile) : nil
  }

  func create(_ draft: SSHProfileEditableDraft) -> SSHProfileMutationOutcome<SSHProfile> {
    lock.withLock { creates += 1 }
    return .succeeded(profile)
  }

  func duplicate(
    _ profileID: UUID,
    _ revision: SSHProfileRevision
  ) -> SSHProfileMutationOutcome<SSHProfile> {
    lock.withLock { duplicates += 1 }
    return .succeeded(profile)
  }
}

extension ActionDispatchResult {
  fileprivate var failureCode: String? {
    guard case .failed(let failure) = self else { return nil }
    return failure.diagnostic.diagnosticCode
  }
}
