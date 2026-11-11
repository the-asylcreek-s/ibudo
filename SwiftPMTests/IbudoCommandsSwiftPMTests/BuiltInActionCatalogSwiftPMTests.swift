import IbudoCore
import IbudoStorage
import Testing

@testable import IbudoCommands

struct BuiltInActionCatalogSwiftPMTests {
  @Test
  func builtInRegistryContainsCurrentDefaultKeymapActionIDs() throws {
    let registry = try ActionRegistry.builtIns()

    let registeredActionIDs = Set(registry.allDescriptors().map(\.id))
    let keymapActionIDs = Set(IbudoKeymap.defaults.bindingEntries.compactMap(\.value.actionID))

    expectTrue(keymapActionIDs.isSubset(of: registeredActionIDs))
    expectTrue(registeredActionIDs.contains("diagnostics.copy_action_context"))
    expectTrue(registeredActionIDs.contains("workspace_tab.create"))
    expectTrue(registeredActionIDs.contains("workspace_tab.select"))
    expectTrue(registeredActionIDs.contains("workspace_tab.rename"))
    expectTrue(registeredActionIDs.contains("workspace_tab.close"))
    expectTrue(registeredActionIDs.contains("workspace.create"))
    expectTrue(registeredActionIDs.contains("workspace.select"))
    expectTrue(registeredActionIDs.contains("workspace.rename"))
    expectTrue(registeredActionIDs.contains("workspace.delete"))
    expectTrue(registeredActionIDs.contains("workspace.next"))
    expectTrue(registeredActionIDs.contains("workspace.previous"))
    expectTrue(registeredActionIDs.contains("file_preview.choose_local_file"))
    expectTrue(registeredActionIDs.contains("file_preview.open"))
    expectTrue(registeredActionIDs.contains("file_tree.open_preview"))
    expectTrue(registeredActionIDs.contains("file_tree.refresh"))
    expectTrue(registeredActionIDs.contains("file_tree.copy_path"))
    expectTrue(registeredActionIDs.contains("file_tree.copy_relative_path"))
    expectTrue(registeredActionIDs.contains("file_tree.reveal_in_finder"))
    expectTrue(registeredActionIDs.contains("file_tree.open_externally"))
    expectTrue(registeredActionIDs.contains("file_tree.toggle_dotfiles"))
    expectTrue(registeredActionIDs.contains("file_tree.toggle_noise"))
    expectTrue(registeredActionIDs.contains("file_preview.refresh"))
    expectTrue(registeredActionIDs.contains("file_preview.copy_path"))
    expectTrue(registeredActionIDs.contains("file_preview.copy_selection"))
    expectTrue(registeredActionIDs.contains("file_preview.reveal_in_finder"))
    expectTrue(registeredActionIDs.contains("file_preview.open_externally"))
    expectTrue(registeredActionIDs.contains("browser.open_url"))
    expectTrue(registeredActionIDs.contains("git.open_changes"))
    expectTrue(registeredActionIDs.contains("git.refresh"))
    expectTrue(registeredActionIDs.contains("git.stage_file"))
    expectTrue(registeredActionIDs.contains("git.unstage_file"))
    expectTrue(registeredActionIDs.contains("git.stage_folder"))
    expectTrue(registeredActionIDs.contains("git.unstage_folder"))
    expectTrue(registeredActionIDs.contains("git.commit"))
    expectTrue(registeredActionIDs.contains("git.open_commit_diff"))
    expectTrue(registeredActionIDs.contains("git.open_stash_diff"))
    expectTrue(registeredActionIDs.contains("git.create_stash"))
    expectTrue(registeredActionIDs.contains("git.apply_stash"))
    expectTrue(registeredActionIDs.contains("git.pop_stash"))
    expectTrue(registeredActionIDs.contains("git.drop_stash"))
    for actionID in ["git.fetch", "git.pull", "git.push", "git.publish"] as [ActionID] {
      expectEqual(registry.allDescriptors().filter { $0.id == actionID }.count, 1)
    }
    for actionID in [
      "github.refresh_pull_requests",
      "github.select_pull_request_list",
      "github.open_create_pull_request_modal",
      "github.create_pull_request",
      "github.open_pull_request",
      "github.checkout_pull_request",
      "github.close_pull_request",
      "github.open_merge_pull_request_modal",
      "github.merge_pull_request",
    ] {
      expectTrue(registeredActionIDs.contains(ActionID(actionID)))
    }
    for actionID in [
      "git.changes.refresh",
      "git.changes.select_file",
      "git.changes.mode_unstaged",
      "git.changes.mode_staged",
      "git.changes.toggle_file_rail",
      "git.changes.stage_selected_file",
      "git.changes.unstage_selected_file",
      "git.changes.previous_file",
      "git.changes.next_file",
      "git.changes.previous_hunk",
      "git.changes.next_hunk",
    ] {
      expectTrue(registeredActionIDs.contains(ActionID(actionID)))
    }
    expectTrue(registeredActionIDs.allSatisfy { !$0.rawValue.contains("hunk_stage") })
    expectTrue(registeredActionIDs.allSatisfy { !$0.rawValue.contains("hunk_unstage") })
  }

  @Test
  func nativeHistoryAndStashActionsHaveTypedPayloadsAndEffects() throws {
    let registry = try ActionRegistry.builtIns()
    let openCommit = try #require(registry.descriptor(for: "git.open_commit_diff"))
    let openStash = try #require(registry.descriptor(for: "git.open_stash_diff"))
    let create = try #require(registry.descriptor(for: "git.create_stash"))
    let apply = try #require(registry.descriptor(for: "git.apply_stash"))
    let pop = try #require(registry.descriptor(for: "git.pop_stash"))
    let drop = try #require(registry.descriptor(for: "git.drop_stash"))

    for descriptor in [openCommit, openStash] {
      expectEqual(descriptor.context, .gitPanel)
      expectEqual(descriptor.payloadSchema.fields, ["target_id": ActionPayloadField(.string)])
      expectEqual(descriptor.sideEffects, [.mutatesSession])
      expectTrue(descriptor.recordsActivity)
      expectTrue(descriptor.asyncHandler != nil)
    }

    expectEqual(
      create.payloadSchema.fields,
      [
        "target": ActionPayloadField(.string),
        "message": ActionPayloadField(.string, required: false),
      ])
    for descriptor in [create, apply, pop, drop] {
      expectEqual(descriptor.context, .gitPanel)
      expectEqual(descriptor.sideEffects, [.mutatesExternalState])
      expectTrue(descriptor.recordsActivity)
      expectTrue(descriptor.asyncHandler != nil)
      expectFalse(descriptor.requiresConfirmation)
      expectEqual(descriptor.confirmationPrompt, nil)
    }
    for descriptor in [apply, pop, drop] {
      expectEqual(descriptor.payloadSchema.fields, ["target_id": ActionPayloadField(.string)])
    }
  }

  @Test
  func paneActionsMutateSession() throws {
    let registry = try ActionRegistry.builtIns()

    expectTrue(
      try #require(registry.descriptor(for: "pane.split_right")).sideEffects.contains(
        .mutatesSession))
    expectTrue(
      try #require(registry.descriptor(for: "pane.split_down")).sideEffects.contains(
        .mutatesSession))
    expectTrue(
      try #require(registry.descriptor(for: "pane.close")).sideEffects.contains(.mutatesSession))
  }

  @Test
  func filePreviewActionsHaveExpectedContextsPayloadsAndSideEffects() throws {
    let registry = try ActionRegistry.builtIns()

    let choose = try #require(registry.descriptor(for: "file_preview.choose_local_file"))
    let open = try #require(registry.descriptor(for: "file_preview.open"))
    let treeOpen = try #require(registry.descriptor(for: "file_tree.open_preview"))

    expectEqual(choose.category, .filePreview)
    expectEqual(choose.context, .workspaceTab)
    expectEqual(choose.payloadSchema, .empty)
    expectTrue(choose.sideEffects.isEmpty)

    for descriptor in [open, treeOpen] {
      let expectedKeys: Set<String> = descriptor.id == treeOpen.id
        ? ["path", "root_path", "remote_root_id"] : ["path", "root_path"]
      expectEqual(Set(descriptor.payloadSchema.fields.keys), expectedKeys)
      expectEqual(descriptor.payloadSchema.fields["path"], ActionPayloadField(.string))
      expectEqual(
        descriptor.payloadSchema.fields["root_path"],
        ActionPayloadField(.string, required: false)
      )
      expectTrue(descriptor.sideEffects.contains(.mutatesSession))
    }
    expectEqual(
      treeOpen.payloadSchema.fields["remote_root_id"],
      ActionPayloadField(.string, required: false))

    expectEqual(open.category, .filePreview)
    expectEqual(open.context, .workspaceTab)
    expectEqual(treeOpen.category, .fileTree)
    expectEqual(treeOpen.context, .fileTreePanel)

    for actionID in [
      "file_preview.refresh",
      "file_preview.copy_path",
      "file_preview.copy_selection",
      "file_preview.reveal_in_finder",
      "file_preview.open_externally",
    ] as [ActionID] {
      let descriptor = try #require(registry.descriptor(for: actionID))

      expectEqual(descriptor.category, .filePreview)
      expectEqual(descriptor.context, .filePreviewPane)
      expectEqual(
        descriptor.payloadSchema.fields,
        [
          "pane_id": ActionPayloadField(.string, required: false)
        ])
      expectTrue(descriptor.sideEffects.isEmpty)
    }
  }

  @Test
  func browserActionsRegisterExpectedFamily() throws {
    let registry = try ActionRegistry.builtIns()
    let openURL = try #require(registry.descriptor(for: "browser.open_url"))
    let browserActionIDs = registry.allDescriptors().map(\.id).filter {
      $0.rawValue.hasPrefix("browser.")
    }

    expectEqual(
      browserActionIDs,
      [
        "browser.open_url",
        "browser.back",
        "browser.forward",
        "browser.reload",
        "browser.copy_url",
        "browser.open_externally",
        "browser.focus_webview",
        "browser.focus_address_bar",
      ])
    expectEqual(openURL.category, .browser)
    expectEqual(openURL.context, .workspaceTab)
    expectEqual(openURL.payloadSchema.fields["url"], ActionPayloadField(.string, required: false))
    expectEqual(
      openURL.payloadSchema.fields["workspace_tab_id"],
      ActionPayloadField(.string, required: false)
    )
    expectEqual(
      openURL.payloadSchema.fields["pane_id"],
      ActionPayloadField(.string, required: false)
    )
    expectEqual(
      openURL.payloadSchema.fields["profile_id"],
      ActionPayloadField(.string, required: false)
    )
    expectTrue(openURL.sideEffects.contains(.mutatesSession))
  }

  @Test
  func browserOpenURLPayloadValidationAllowsOmittedURL() throws {
    let registry = try ActionRegistry.builtIns()

    Self.assertValid(registry.validate(ActionRequest(id: "browser.open_url")))
    Self.assertValid(
      registry.validate(
        ActionRequest(id: "browser.open_url", payload: ["url": .string("example.com")])
      ))
    Self.assertValid(
      registry.validate(
        ActionRequest(
          id: "browser.open_url",
          payload: [
            "url": .string("example.com"),
            "workspace_tab_id": .string("tab-1"),
            "pane_id": .string("pane-1"),
            "profile_id": .string("default"),
          ]
        )
      ))
  }

  @Test
  func filePreviewOpenPayloadValidationRequiresPathOnly() throws {
    let registry = try ActionRegistry.builtIns()

    Self.assertInvalid(
      registry.validate(ActionRequest(id: "file_preview.open")),
      .missingRequiredPayload(actionID: "file_preview.open", key: "path")
    )
    Self.assertInvalid(
      registry.validate(ActionRequest(id: "file_tree.open_preview")),
      .missingRequiredPayload(actionID: "file_tree.open_preview", key: "path")
    )
    Self.assertValid(
      registry.validate(
        ActionRequest(id: "file_preview.open", payload: ["path": .string("/repo/file.md")])
      ))
    Self.assertValid(
      registry.validate(
        ActionRequest(
          id: "file_tree.open_preview",
          payload: ["path": .string("file.md"), "root_path": .string("/repo")]
        )
      ))
  }

  @Test
  func fileTreeActionsHaveExpectedContextsPayloadsAndSideEffects() throws {
    let registry = try ActionRegistry.builtIns()

    let refresh = try #require(registry.descriptor(for: "file_tree.refresh"))
    let copyPath = try #require(registry.descriptor(for: "file_tree.copy_path"))
    let copyRelative = try #require(registry.descriptor(for: "file_tree.copy_relative_path"))
    let reveal = try #require(registry.descriptor(for: "file_tree.reveal_in_finder"))
    let openExternal = try #require(registry.descriptor(for: "file_tree.open_externally"))
    let dotfiles = try #require(registry.descriptor(for: "file_tree.toggle_dotfiles"))
    let noise = try #require(registry.descriptor(for: "file_tree.toggle_noise"))

    for descriptor in [refresh, copyPath, copyRelative, reveal, openExternal, dotfiles, noise] {
      expectEqual(descriptor.category, .fileTree)
      expectEqual(descriptor.context, .fileTreePanel)
    }

    expectEqual(
      refresh.payloadSchema.fields, [
        "path": ActionPayloadField(.string, required: false),
        "remote_root_id": ActionPayloadField(.string, required: false),
      ])
    expectTrue(refresh.sideEffects.isEmpty)

    for descriptor in [copyPath, reveal, openExternal] {
      expectEqual(descriptor.payloadSchema.fields, [
        "path": ActionPayloadField(.string),
        "remote_root_id": ActionPayloadField(.string, required: false),
      ])
      expectTrue(descriptor.sideEffects.contains(.mutatesExternalState))
    }

    expectEqual(
      copyRelative.payloadSchema.fields,
      [
        "path": ActionPayloadField(.string),
        "root_path": ActionPayloadField(.string),
        "remote_root_id": ActionPayloadField(.string, required: false),
      ]
    )
    expectTrue(copyRelative.sideEffects.contains(.mutatesExternalState))

    expectEqual(dotfiles.payloadSchema, .empty)
    expectTrue(dotfiles.sideEffects.isEmpty)
    expectEqual(noise.payloadSchema, .empty)
    expectTrue(noise.sideEffects.isEmpty)
  }

  @Test
  func defaultFilePreviewRuntimeIsUnavailable() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())

    expectEqual(
      dispatcher.dispatch(
        ActionRequest(id: "file_preview.choose_local_file"),
        context: ActionContextSnapshot(
          workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Main")
        )
      ),
      .unavailable(
        ActionUnavailable(
          reason: "File preview runtime is not available.",
          diagnosticCode: "missing_file_preview_runtime"
        ))
    )
  }

  @Test
  func gitDiscardRemainsUnavailableAndDestructiveWorkflowsAreAbsent() throws {
    let descriptor = try #require(
      try ActionRegistry.builtIns().descriptor(for: "git.discard_selected"))

    expectTrue(descriptor.requiresConfirmation)
    expectTrue(descriptor.sideEffects.contains(.mutatesExternalState))
    expectTrue(descriptor.recordsActivity)

    for actionID in [
      "git.stage_line",
      "git.unstage_line",
      "git.restore_file",
      "git.clean",
      "git.checkout_file",
    ] as [ActionID] {
      expectTrue(try ActionRegistry.builtIns().descriptor(for: actionID) == nil)
    }
  }

  @Test
  func gitActionsHaveExpectedDescriptorsPayloadsAndSideEffects() throws {
    let registry = try ActionRegistry.builtIns()
    let openChanges = try #require(registry.descriptor(for: "git.open_changes"))
    let refresh = try #require(registry.descriptor(for: "git.refresh"))
    let stageFile = try #require(registry.descriptor(for: "git.stage_file"))
    let unstageFile = try #require(registry.descriptor(for: "git.unstage_file"))
    let stageFolder = try #require(registry.descriptor(for: "git.stage_folder"))
    let unstageFolder = try #require(registry.descriptor(for: "git.unstage_folder"))
    let commit = try #require(registry.descriptor(for: "git.commit"))

    expectEqual(openChanges.title, "Open Changes Pane")
    expectEqual(refresh.title, "Refresh Git")
    expectEqual(stageFile.title, "Stage File")
    expectEqual(unstageFile.title, "Unstage File")
    expectEqual(stageFolder.title, "Stage Folder")
    expectEqual(unstageFolder.title, "Unstage Folder")
    expectEqual(commit.title, "Commit")

    expectEqual(openChanges.context, .workspaceTab)
    for descriptor in [
      refresh, stageFile, unstageFile, stageFolder, unstageFolder, commit,
    ] {
      expectEqual(descriptor.category, .git)
      expectEqual(descriptor.context, .gitPanel)
      expectFalse(descriptor.requiresConfirmation)
    }

    expectEqual(
      openChanges.payloadSchema.fields,
      ["path": ActionPayloadField(.string, required: false)]
    )
    expectEqual(refresh.payloadSchema, .empty)
    expectEqual(
      stageFile.payloadSchema.fields,
      ["path": ActionPayloadField(.string)]
    )
    expectEqual(
      unstageFile.payloadSchema.fields,
      ["path": ActionPayloadField(.string)]
    )
    let folderPayloadFields = [
      "path": ActionPayloadField(.string),
      "section": ActionPayloadField(.string),
    ]
    expectEqual(stageFolder.payloadSchema.fields, folderPayloadFields)
    expectEqual(unstageFolder.payloadSchema.fields, folderPayloadFields)
    expectEqual(
      commit.payloadSchema.fields,
      ["message": ActionPayloadField(.string, required: false)]
    )

    expectTrue(openChanges.sideEffects.contains(.mutatesSession))
    expectTrue(refresh.sideEffects.isEmpty)
    expectTrue(stageFile.sideEffects.contains(.mutatesExternalState))
    expectTrue(unstageFile.sideEffects.contains(.mutatesExternalState))
    expectTrue(stageFolder.sideEffects.contains(.mutatesExternalState))
    expectTrue(unstageFolder.sideEffects.contains(.mutatesExternalState))
    expectTrue(commit.sideEffects.contains(.mutatesExternalState))

    expectFalse(openChanges.recordsActivity)
    expectTrue(refresh.recordsActivity)
    expectTrue(stageFile.recordsActivity)
    expectTrue(unstageFile.recordsActivity)
    expectTrue(stageFolder.recordsActivity)
    expectTrue(unstageFolder.recordsActivity)
    expectTrue(commit.recordsActivity)
  }

  @Test
  func gitActionPayloadValidationRequiresSnapshotPathAndAllowsDraftBackedCommit() throws {
    let registry = try ActionRegistry.builtIns()

    Self.assertValid(registry.validate(ActionRequest(id: "git.open_changes")))
    Self.assertValid(
      registry.validate(
        ActionRequest(id: "git.open_changes", payload: ["path": .string("README.md")])
      ))
    Self.assertInvalid(
      registry.validate(ActionRequest(id: "git.stage_file")),
      .missingRequiredPayload(actionID: "git.stage_file", key: "path")
    )
    Self.assertInvalid(
      registry.validate(ActionRequest(id: "git.unstage_file")),
      .missingRequiredPayload(actionID: "git.unstage_file", key: "path")
    )
    Self.assertValid(registry.validate(ActionRequest(id: "git.commit")))

    Self.assertValid(
      registry.validate(
        ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")])
      ))
    Self.assertValid(
      registry.validate(
        ActionRequest(id: "git.unstage_file", payload: ["path": .string("README.md")])
      ))
    Self.assertValid(
      registry.validate(
        ActionRequest(id: "git.commit", payload: ["message": .string("Update README")])
      ))
  }

  @Test
  func terminalClearRequiresFocusedTerminalPane() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())

    let result = dispatcher.dispatch(
      ActionRequest(id: "terminal.clear"), context: ActionContextSnapshot())

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "No focused terminal pane is available.",
          diagnosticCode: "missing_terminal_pane"
        ))
    )
  }

  @Test
  func terminalClearIsRuntimeUnavailableWithFocusedTerminalPane() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let pane = PaneActionContext(id: "pane-1", index: 0, kind: .terminal, title: "Terminal")
    let context = ActionContextSnapshot(
      keyboardOwnerPane: pane,
      selectedPane: pane,
      deliveryTargetPane: pane
    )

    let result = dispatcher.dispatch(ActionRequest(id: "terminal.clear"), context: context)

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Terminal runtime is not available yet.",
          diagnosticCode: "missing_terminal_runtime"
        ))
    )
  }

  @Test
  func terminalClearFallsBackToCommandDeliveryTargetPane() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let context = ActionContextSnapshot(
      selectedPane: PaneActionContext(id: "pane-1", index: 0, kind: .filePreview, title: "Preview"),
      deliveryTargetPane: PaneActionContext(
        id: "pane-2",
        index: 1,
        kind: .terminal,
        title: "Terminal"
      )
    )

    let result = dispatcher.dispatch(ActionRequest(id: "terminal.clear"), context: context)

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Terminal runtime is not available yet.",
          diagnosticCode: "missing_terminal_runtime"
        ))
    )
  }

  @Test
  func terminalClearIsRuntimeUnavailableWithFocusedSSHTerminalPane() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let pane = PaneActionContext(id: "pane-1", index: 0, kind: .sshTerminal, title: "ssh")
    let context = ActionContextSnapshot(
      keyboardOwnerPane: pane,
      selectedPane: pane,
      deliveryTargetPane: pane
    )

    let result = dispatcher.dispatch(ActionRequest(id: "terminal.clear"), context: context)

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Terminal runtime is not available yet.",
          diagnosticCode: "missing_terminal_runtime"
        ))
    )
  }

  @Test
  func terminalReloadConfigIsRegisteredForPaletteWithoutDefaultKeymapBinding() throws {
    let registry = try ActionRegistry.builtIns()
    let descriptor = try #require(registry.descriptor(for: "terminal.reload_config"))

    expectEqual(descriptor.title, "Reload Terminal Config")
    expectEqual(descriptor.category, .terminal)
    expectEqual(descriptor.context, .workspace)
    expectTrue(descriptor.sideEffects.contains(.mutatesConfig))
    expectFalse(descriptor.requiresConfirmation)

    let keymapActionIDs = Set(IbudoKeymap.defaults.bindingEntries.compactMap(\.value.actionID))
    expectFalse(keymapActionIDs.contains("terminal.reload_config"))
  }

  @Test
  func workspaceActionsHaveSessionOnlySideEffects() throws {
    let registry = try ActionRegistry.builtIns()

    for actionID in [
      "workspace.create",
      "workspace.select",
      "workspace.rename",
      "workspace.delete",
      "workspace.next",
      "workspace.previous",
    ] as [ActionID] {
      let descriptor = try #require(registry.descriptor(for: actionID))

      expectEqual(descriptor.category, .workspace)
      expectTrue(descriptor.sideEffects.contains(.mutatesSession))
      expectFalse(descriptor.sideEffects.contains(.mutatesExternalState))
    }

    expectFalse(try #require(registry.descriptor(for: "workspace.delete")).requiresConfirmation)
  }

  @Test
  func workspacePayloadValidationRejectsMissingRequiredKeys() throws {
    let registry = try ActionRegistry.builtIns()

    Self.assertInvalid(
      registry.validate(ActionRequest(id: "workspace.select")),
      .missingRequiredPayload(actionID: "workspace.select", key: "workspace_id")
    )
    Self.assertInvalid(
      registry.validate(
        ActionRequest(id: "workspace.rename", payload: ["workspace_id": .string("w1")])
      ),
      .missingRequiredPayload(actionID: "workspace.rename", key: "name")
    )
    Self.assertInvalid(
      registry.validate(ActionRequest(id: "workspace.delete")),
      .missingRequiredPayload(actionID: "workspace.delete", key: "workspace_id")
    )
    Self.assertInvalid(
      registry.validate(
        ActionRequest(id: "workspace.next", payload: ["workspace_id": .string("w1")])
      ),
      .unknownPayloadKey(actionID: "workspace.next", key: "workspace_id")
    )
    Self.assertInvalid(
      registry.validate(
        ActionRequest(id: "workspace.previous", payload: ["workspace_id": .string("w1")])
      ),
      .unknownPayloadKey(actionID: "workspace.previous", key: "workspace_id")
    )
  }

  @Test
  func workspaceCreateAllowsMissingAndWhitespaceNamePayload() throws {
    let registry = try ActionRegistry.builtIns()

    Self.assertValid(registry.validate(ActionRequest(id: "workspace.create")))
    Self.assertValid(
      registry.validate(
        ActionRequest(id: "workspace.create", payload: ["name": .string("  \n ")])
      ))
  }

  @Test
  func workspaceDispatcherAvailabilityUsesInjectedEvaluators() throws {
    let unavailable = ActionUnavailable(
      reason: "Only one workspace is available.",
      diagnosticCode: "single_workspace"
    )
    let registry = try ActionRegistry.builtIns(
      workspaceActions: WorkspaceActionHandlers(
        createAvailability: { _, _ in .available },
        create: unavailableWorkspaceHandler,
        selectAvailability: { _, _ in .available },
        select: unavailableWorkspaceHandler,
        renameAvailability: { _, _ in .available },
        rename: unavailableWorkspaceHandler,
        deleteAvailability: { _, _ in .available },
        delete: unavailableWorkspaceHandler,
        nextAvailability: { _, _ in .unavailable(unavailable) },
        next: unavailableWorkspaceHandler,
        previousAvailability: { _, _ in .unavailable(unavailable) },
        previous: unavailableWorkspaceHandler
      )
    )
    let dispatcher = ActionDispatcher(registry: registry)

    expectEqual(
      dispatcher.availability(
        ActionRequest(id: "workspace.next"), context: ActionContextSnapshot()),
      .unavailable(unavailable)
    )
    expectEqual(
      dispatcher.availability(
        ActionRequest(id: "workspace.previous"),
        context: ActionContextSnapshot()
      ),
      .unavailable(unavailable)
    )
  }

  @Test
  func defaultWorkspaceDescriptorAvailabilityIsRuntimeUnavailable() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())

    expectEqual(
      dispatcher.availability(
        ActionRequest(id: "workspace.next"), context: ActionContextSnapshot()),
      .unavailable(
        ActionUnavailable(
          reason: "Workspace runtime is not available for workspace.next.",
          diagnosticCode: "missing_workspace_runtime"
        ))
    )
  }

  @Test
  func actionContextSnapshotEqualityIncludesWorkspaceContext() {
    let base = ActionContextSnapshot(
      workspace: WorkspaceActionContext(id: "workspace-1", index: 2, name: "Feature")
    )

    expectNotEqual(
      base,
      ActionContextSnapshot(
        workspace: WorkspaceActionContext(id: "workspace-2", index: 2, name: "Feature")
      ))
    expectNotEqual(
      base,
      ActionContextSnapshot(
        workspace: WorkspaceActionContext(id: "workspace-1", index: 3, name: "Feature")
      ))
    expectNotEqual(
      base,
      ActionContextSnapshot(
        workspace: WorkspaceActionContext(id: "workspace-1", index: 2, name: "Review")
      ))
  }

  @Test
  func workspaceContextDoesNotAddKeymapContext() {
    let contexts = ActionContextDeriver.activeContexts(
      for: ActionContextSnapshot(
        workspace: WorkspaceActionContext(id: "workspace-1", index: 2, name: "Feature")
      ))

    expectEqual(contexts, [.workspace])
    expectFalse(KeymapContext.allCases.map(\.rawValue).contains("WorkspaceAction"))
  }

  @Test
  func browserPaneContextRequiresBrowserKeyboardOwner() {
    let browserPane = PaneActionContext(id: "browser-1", index: 0, kind: .browser, title: "Browser")

    expectEqual(
      ActionContextDeriver.activeContexts(
        for: ActionContextSnapshot(
          workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Tab"),
          keyboardOwnerPane: browserPane,
          selectedPane: browserPane
        )),
      [.browserPane, .workspaceTab, .workspace]
    )
    expectEqual(
      ActionContextDeriver.activeContexts(
        for: ActionContextSnapshot(
          workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Tab"),
          selectedPane: browserPane
        )),
      [.workspaceTab, .workspace]
    )
  }

  @Test
  func resetSessionRestoreRequiresDestructiveConfirmationAndMutatesSession() throws {
    let descriptor = try #require(
      try ActionRegistry.builtIns().descriptor(for: "diagnostics.reset_session_restore"))

    expectEqual(descriptor.title, "Reset Session Restore")
    expectEqual(descriptor.category, .diagnostics)
    expectEqual(descriptor.context, .workspace)
    expectTrue(descriptor.sideEffects.contains(.mutatesSession))
    expectTrue(descriptor.requiresConfirmation)
    expectEqual(
      descriptor.confirmationPrompt,
      ActionConfirmationPrompt(
        id: "reset-session-restore",
        title: "Reset Session Restore",
        message: "Clear saved session restore state? Open terminals keep running. Local sessions not saved again will close on the next launch.",
        destructive: true
      )
    )
  }

  @Test
  func resetSessionRestoreHasNoDefaultKeymapBinding() throws {
    let keymapActionIDs = Set(IbudoKeymap.defaults.bindings.compactMap(\.value.actionID))

    expectFalse(keymapActionIDs.contains("diagnostics.reset_session_restore"))
  }

  @Test
  func resetSessionRestoreIsDispatchableByID() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        sessionRestoreDiagnosticActions: SessionRestoreDiagnosticActionHandlers(
          resetSessionRestore: { request, _, confirmation in
            guard confirmation == .confirmed("reset-session-restore") else {
              return .failed(
                ActionDispatchFailure(
                  message: "Wrong confirmation.",
                  diagnostic: ActionDispatchDiagnostic(
                    actionID: request.id,
                    domain: .system,
                    severity: .error,
                    recovery: .needsUserAction,
                    message: "Wrong confirmation.",
                    diagnosticCode: "wrong_confirmation"
                  )
                ))
            }
            return .succeeded(ActionDispatchReceipt(actionID: request.id))
          }
        )
      )
    )

    let result = dispatcher.dispatch(
      ActionRequest(id: "diagnostics.reset_session_restore"),
      context: ActionContextSnapshot(),
      confirmation: .confirmed("reset-session-restore")
    )

    expectEqual(
      result,
      ActionDispatchResult.succeeded(
        ActionDispatchReceipt(actionID: "diagnostics.reset_session_restore")))
  }

  @Test
  func descriptorsDoNotExposeShortcutBindings() throws {
    let descriptor = try #require(
      try ActionRegistry.builtIns().descriptor(for: "command_palette.open"))
    let mirrorLabels = Set(Mirror(reflecting: descriptor).children.compactMap(\.label))

    expectFalse(mirrorLabels.contains("shortcut"))
    expectFalse(mirrorLabels.contains("defaultShortcut"))
    expectFalse(mirrorLabels.contains("keybinding"))
    expectFalse(mirrorLabels.contains("keyBinding"))
  }

  private static func assertValid(_ result: ActionRequestValidationResult) {
    switch result {
    case .valid:
      break
    case .invalid(let failure):
      Issue.record("Expected valid action request, got \(failure)")
    }
  }

  private static func assertInvalid(
    _ result: ActionRequestValidationResult,
    _ expected: ActionRequestValidationFailure
  ) {
    switch result {
    case .valid(let success):
      Issue.record("Expected invalid action request, got \(success.canonicalID)")
    case .invalid(let failure):
      expectEqual(failure, expected)
    }
  }
}

private let unavailableWorkspaceHandler: ActionHandler = { request, _, _ in
  .unavailable(
    ActionUnavailable(
      reason: "Workspace action not configured for \(request.id.rawValue).",
      diagnosticCode: "workspace_action_missing"
    ))
}
