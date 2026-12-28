import IbudoCommands
import IbudoCore
import Testing

struct ActionRootSearchSourceSwiftPMTests {
  @Test
  func availableActionsBecomeCommandRows() throws {
    let registry = try ActionRegistry(descriptors: [
      Self.descriptor(
        id: "diagnostics.copy_action_context",
        title: "Copy Action Context",
        availability: { _, _ in .available })
    ])
    let source = ActionRootSearchSource(
      registry: registry,
      shortcutLabels: ["diagnostics.copy_action_context": ShortcutDisplay(strokes: [["⇧", "⌘", "C"]])]
    )

    let rows = source.rows(context: RootSearchContext.empty)

    expectEqual(rows.map(\.id), ["action:diagnostics.copy_action_context"])
    expectEqual(rows.first?.kind, .action)
    expectEqual(rows.first?.typeLabel, "Command")
    expectEqual(rows.first?.context, .workspace)
    expectEqual(rows.first?.shortcut, ShortcutDisplay(strokes: [["⇧", "⌘", "C"]]))
    expectEqual(rows.first?.actionCategory, .diagnostics)
    expectEqual(rows.first?.primaryAction.actionID, "diagnostics.copy_action_context")
  }

  @Test
  func payloadSpecificShortcutLabelDoesNotLabelPayloadFreeRow() throws {
    let registry = try ActionRegistry(descriptors: [
      Self.descriptor(
        id: "workspace_tab.goto",
        title: "Go to Tab"
      )
    ])
    let source = ActionRootSearchSource(
      registry: registry,
      shortcut: { request in
        request == ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(1)])
          ? ShortcutDisplay(strokes: [["⌃", "."], ["1"]], isLeaderSequence: true)
          : nil
      }
    )

    let rows = source.rows(context: RootSearchContext.empty)

    expectEqual(rows.first?.shortcut, nil)
  }

  @Test
  func payloadFreeShortcutLabelStillLabelsPayloadFreeRow() throws {
    let registry = try ActionRegistry(descriptors: [
      Self.descriptor(
        id: "workspace_tab.create",
        title: "New Tab"
      )
    ])
    let source = ActionRootSearchSource(
      registry: registry,
      shortcut: { request in
        request == ActionRequest(id: "workspace_tab.create")
          ? ShortcutDisplay(strokes: [["⌃", "."], ["n"]], isLeaderSequence: true) : nil
      }
    )

    let rows = source.rows(context: RootSearchContext.empty)

    expectEqual(
      rows.first?.shortcut, ShortcutDisplay(strokes: [["⌃", "."], ["n"]], isLeaderSequence: true))
  }

  @Test
  func unavailableAndHiddenActionsAreExcluded() throws {
    let registry = try ActionRegistry(descriptors: [
      Self.descriptor(
        id: "pane.close",
        title: "Close Pane",
        availability: { _, _ in
          .unavailable(ActionUnavailable(reason: "No pane.", diagnosticCode: "missing_pane"))
        }
      ),
      Self.descriptor(
        id: "internal.hidden",
        title: "Hidden",
        availability: { _, _ in
          .hidden(ActionUnavailable(reason: "Hidden.", diagnosticCode: "hidden"))
        }
      ),
    ])
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    expectTrue(source.rows(context: RootSearchContext.empty).isEmpty)
  }

  @Test
  func actionsThatAreNotListedInThePaletteRootAreExcluded() throws {
    let registry = try ActionRegistry(descriptors: [
      Self.descriptor(id: "git.fetch", title: "Fetch"),
      Self.descriptor(id: "git.fetch_all", title: "Fetch All Remotes", listsInPaletteRoot: false),
    ])
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    expectEqual(source.rows(context: RootSearchContext.empty).map(\.id), ["action:git.fetch"])
  }

  @Test
  func actionRowsUseSharedAvailability() throws {
    let registry = try ActionRegistry(descriptors: [
      Self.descriptor(
        id: "pane.close",
        title: "Close Pane"
      )
    ])
    let source = ActionRootSearchSource(
      registry: registry,
      shortcutLabels: [:],
      availability: { request, _ in
        request.id == "pane.close"
          ? .unavailable(ActionUnavailable(reason: "No pane.", diagnosticCode: "missing_pane"))
          : .available
      }
    )

    let rows = source.rows(context: RootSearchContext.empty)

    expectTrue(rows.isEmpty)
  }

  @Test
  func availablePaneDragDropActionsWithRequiredPayloadAreStillExcluded() throws {
    let registry = try ActionRegistry.builtIns(paneActions: availablePaneHandlers())
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let rows = source.rows(context: RootSearchContext.empty)
    let actionIDs = Set(rows.compactMap(\.actionID).map(\.rawValue))

    expectFalse(actionIDs.contains("pane.reorder_in_slot"))
    expectFalse(actionIDs.contains("pane.move_to_slot"))
    expectFalse(actionIDs.contains("pane.split_with_pane"))
    expectFalse(actionIDs.contains("workspace_tab.goto"))
  }

  @Test
  func snippetActionsWithRequiredPayloadAreExcludedFromGenericRows() throws {
    let registry = try ActionRegistry.builtIns(
      snippetActions: SnippetActionHandlers.unavailable
    )
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let rows = source.rows(context: RootSearchContext.empty)
    let actionIDs = Set(rows.compactMap(\.actionID).map(\.rawValue))

    expectNotNil(registry.descriptor(for: "snippet.paste"))
    expectNotNil(registry.descriptor(for: "snippet.copy"))
    expectNotNil(registry.descriptor(for: "snippet.create"))
    expectNotNil(registry.descriptor(for: "snippet.edit"))
    expectNotNil(registry.descriptor(for: "snippet.update"))
    expectNotNil(registry.descriptor(for: "snippet.delete"))
    expectFalse(actionIDs.contains("snippet.paste"))
    expectFalse(actionIDs.contains("snippet.copy"))
    expectFalse(actionIDs.contains("snippet.create"))
    expectFalse(actionIDs.contains("snippet.edit"))
    expectFalse(actionIDs.contains("snippet.update"))
    expectFalse(actionIDs.contains("snippet.delete"))
  }

  @MainActor @Test
  func filePreviewChooserIsVisibleAndRequiredOpenActionsAreExcludedFromGenericRows() throws {
    let registry = try ActionRegistry.builtIns(filePreviewActions: filePreviewHandlers())
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let rows = source.rows(
      context: RootSearchContext(
        capturedActionContext: ActionContextSnapshot(
          workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Main"),
          activePanelMode: .files
        ),
        activeContexts: [.workspaceTab, .fileTreePanel, .workspace],
        paletteOpen: false
      ))
    let actionIDs = Set(rows.compactMap(\.actionID))

    expectTrue(actionIDs.contains("file_preview.choose_local_file"))
    expectFalse(actionIDs.contains("file_preview.open"))
    expectFalse(actionIDs.contains("file_tree.open_preview"))
  }

  @MainActor @Test
  func filePreviewCopySelectionRowRespectsInjectedSelectionAvailability() throws {
    let unavailable = ActionUnavailable(
      reason: "No selected text is available.",
      diagnosticCode: "missing_file_preview_selection"
    )
    let registry = try ActionRegistry.builtIns(
      filePreviewActions: filePreviewHandlers(
        copySelectionAvailability: { _ in .unavailable(unavailable) }
      ))
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let rows = source.rows(
      context: RootSearchContext(
        capturedActionContext: ActionContextSnapshot(
          selectedPane: PaneActionContext(
            id: "preview-1",
            index: 0,
            kind: .filePreview,
            title: "README.md"
          ),
          deliveryTargetPane: PaneActionContext(
            id: "preview-1",
            index: 0,
            kind: .filePreview,
            title: "README.md"
          )
        ),
        activeContexts: [.filePreviewPane, .workspaceTab, .workspace],
        paletteOpen: false
      ))
    let actionIDs = Set(rows.compactMap(\.actionID))

    expectFalse(actionIDs.contains("file_preview.copy_selection"))
    expectTrue(actionIDs.contains("file_preview.copy_path"))
  }

  @MainActor @Test
  func filePreviewCopySelectionRowAppearsWhenSelectionAvailabilityIsAvailable() throws {
    let registry = try ActionRegistry.builtIns(filePreviewActions: filePreviewHandlers())
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let rows = source.rows(
      context: RootSearchContext(
        capturedActionContext: ActionContextSnapshot(
          selectedPane: PaneActionContext(
            id: "preview-1",
            index: 0,
            kind: .filePreview,
            title: "README.md"
          ),
          deliveryTargetPane: PaneActionContext(
            id: "preview-1",
            index: 0,
            kind: .filePreview,
            title: "README.md"
          )
        ),
        activeContexts: [.filePreviewPane, .workspaceTab, .workspace],
        paletteOpen: false
      ))
    let actionIDs = Set(rows.compactMap(\.actionID))

    expectTrue(actionIDs.contains("file_preview.copy_selection"))
  }

  @Test
  func openPaletteActionIsExcludedWhenPaletteIsOpen() throws {
    let registry = try ActionRegistry(descriptors: [
      Self.descriptor(
        id: "command_palette.open",
        title: "Open Command Palette",
        availability: { _, _ in .available })
    ])
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    expectTrue(
      source.rows(
        context: RootSearchContext(
          capturedActionContext: ActionContextSnapshot(),
          activeContexts: [.commandPalette],
          paletteOpen: true
        )
      ).isEmpty)
  }

  @Test
  func actionsOutsideActiveContextsAreExcluded() throws {
    let registry = try ActionRegistry(descriptors: [
      Self.descriptor(
        id: "terminal.reload_config",
        title: "Reload Terminal Config",
        context: .terminalPane,
        availability: { _, _ in .available }),
      Self.descriptor(
        id: "diagnostics.copy_action_context",
        title: "Copy Action Context",
        context: .workspace,
        availability: { _, _ in .available }),
    ])
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let rows = source.rows(
      context: RootSearchContext(
        capturedActionContext: ActionContextSnapshot(),
        activeContexts: [.workspace],
        paletteOpen: false
      ))

    expectEqual(rows.map(\.id), ["action:diagnostics.copy_action_context"])
  }

  @MainActor @Test
  func browserRowsRequireFreshBrowserKeyboardOwnerAndLiveAvailability() throws {
    let handlers = BrowserActionHandlers(
      openURL: { _, _ in .succeeded },
      paneActionAvailability: { request, context in
        guard context.keyboardOwnerPane?.kind == .browser else {
          return .unavailable(
            ActionUnavailable(reason: "No browser owner.", diagnosticCode: "missing_browser"))
        }
        return request.actionID == "browser.forward"
          ? .unavailable(
            ActionUnavailable(reason: "Cannot go forward.", diagnosticCode: "forward_unavailable"))
          : .available
      })
    let registry = try ActionRegistry.builtIns(browserActions: handlers)
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])
    let browserContext = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Main"),
      keyboardOwnerPane: PaneActionContext(
        id: "browser-1", index: 0, kind: .browser, title: "Browser"))

    let rows = source.rows(
      context: RootSearchContext(
        capturedActionContext: browserContext,
        activeContexts: [.browserPane, .workspaceTab, .workspace],
        paletteOpen: false))
    let actionIDs = Set(rows.compactMap(\.actionID))

    expectTrue(actionIDs.contains("browser.back"))
    expectTrue(actionIDs.contains("browser.reload"))
    expectFalse(actionIDs.contains("browser.forward"))
    let outsideBrowserActionIDs = Set(
      source.rows(
        context: RootSearchContext(
          capturedActionContext: ActionContextSnapshot(),
          activeContexts: [.workspaceTab, .workspace],
          paletteOpen: false))
        .compactMap(\.actionID))
    expectFalse(outsideBrowserActionIDs.contains("browser.back"))
    expectFalse(outsideBrowserActionIDs.contains("browser.forward"))
    expectFalse(outsideBrowserActionIDs.contains("browser.reload"))
  }

  @Test
  func payloadFreeWorkspaceTabActionsAreVisibleWithUnavailablePaneRuntime() throws {
    let registry = try ActionRegistry.builtIns()
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let workspaceTabRows = source.rows(context: RootSearchContext.empty).filter {
      $0.actionID?.rawValue.hasPrefix("workspace_tab.") == true
    }

    expectNotNil(registry.descriptor(for: "workspace_tab.goto"))
    expectNil(registry.descriptor(for: "workspace_tab.first"))
    expectNil(registry.descriptor(for: "workspace_tab.last"))
    expectEqual(
      workspaceTabRows.map(\.id),
      [
        "action:workspace_tab.create", "action:workspace_tab.open_rename_modal",
        "action:workspace_tab.clear_title", "action:workspace_tab.move_left",
        "action:workspace_tab.move_right", "action:workspace_tab.close",
      ]
    )
    let firstRow = try #require(workspaceTabRows.first)
    expectEqual(firstRow.title, "New Tab")
    expectEqual(firstRow.subtitle, "Tab")
  }

  @Test
  func injectedToggleSnippetsSidebarCanBecomeAWorkspaceTabActionRow() throws {
    let registry = try ActionRegistry.builtIns(
      workspaceTabActions: workspaceTabHandlers(
        toggleSnippetsSidebarAvailability: { _, _ in .available },
        toggleSnippetsSidebar: { request, _, _ in
          .succeeded(ActionDispatchReceipt(actionID: request.id))
        },
        toggleFilesSidebarAvailability: { _, _ in
          .unavailable(ActionUnavailable(reason: "Hidden", diagnosticCode: "hidden"))
        },
        toggleFilesSidebar: actionRootSearchWorkspaceTabUnavailableHandler
      )
    )
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let actionIDs = source.rows(context: RootSearchContext.empty).compactMap(\.actionID)

    expectTrue(actionIDs.contains("workspace_tab.toggle_snippets_sidebar"))
  }

  @Test
  func injectedToggleGitSidebarCanBecomeAWorkspaceTabActionRow() throws {
    let registry = try ActionRegistry.builtIns(
      workspaceTabActions: workspaceTabHandlers(
        toggleSnippetsSidebarAvailability: { _, _ in
          .unavailable(ActionUnavailable(reason: "Hidden", diagnosticCode: "hidden"))
        },
        toggleSnippetsSidebar: actionRootSearchWorkspaceTabUnavailableHandler,
        toggleFilesSidebarAvailability: { _, _ in
          .unavailable(ActionUnavailable(reason: "Hidden", diagnosticCode: "hidden"))
        },
        toggleFilesSidebar: actionRootSearchWorkspaceTabUnavailableHandler,
        toggleGitSidebarAvailability: { _, _ in .available },
        toggleGitSidebar: { request, _, _ in
          .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
      )
    )
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let actionIDs = source.rows(context: RootSearchContext.empty).compactMap(\.actionID)

    expectTrue(actionIDs.contains("workspace_tab.toggle_git_sidebar"))
  }

  @MainActor @Test
  func openDiffPaneIsVisibleFromResolvedWorkspaceTabContext() throws {
    let registry = try ActionRegistry.builtIns(
      gitActions: GitActionHandlers(openDiffPane: { _, _, _ in .succeeded })
    )
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Main"),
      repo: RepoActionContext(root: "/tmp/repo")
    )

    let actionIDs = source.rows(
      context: RootSearchContext(
        capturedActionContext: context,
        activeContexts: [.terminalPane, .workspaceTab, .workspace],
        paletteOpen: true
      )
    ).compactMap(\.actionID)

    expectTrue(actionIDs.contains("git.open_diff_pane"))
  }

  @Test
  func payloadFreeWorkspaceActionsAreVisibleAndRequiredPayloadWorkspaceActionsAreHidden() throws {
    let registry = try ActionRegistry.builtIns(workspaceActions: workspaceHandlers())
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let actionIDs = Set(source.rows(context: RootSearchContext.empty).compactMap(\.actionID))

    expectTrue(actionIDs.contains("workspace.create"))
    expectTrue(actionIDs.contains("workspace.next"))
    expectTrue(actionIDs.contains("workspace.previous"))
    expectFalse(actionIDs.contains("workspace.select"))
    expectFalse(actionIDs.contains("workspace.rename"))
    expectFalse(actionIDs.contains("workspace.delete"))
  }

  @Test
  func workspaceRootSearchRowsRespectInjectedAvailability() throws {
    let registry = try ActionRegistry.builtIns(
      workspaceActions: workspaceHandlers(
        nextAvailability: { _, _ in
          .unavailable(
            ActionUnavailable(
              reason: "Only one workspace is available.",
              diagnosticCode: "single_workspace"
            ))
        },
        previousAvailability: { _, _ in
          .unavailable(
            ActionUnavailable(
              reason: "Only one workspace is available.",
              diagnosticCode: "single_workspace"
            ))
        }
      )
    )
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let actionIDs = Set(source.rows(context: RootSearchContext.empty).compactMap(\.actionID))

    expectTrue(actionIDs.contains("workspace.create"))
    expectFalse(actionIDs.contains("workspace.next"))
    expectFalse(actionIDs.contains("workspace.previous"))
  }

  @Test
  func workspaceRootSearchRowsIncludeAvailableInjectedNavigationActions() throws {
    let registry = try ActionRegistry.builtIns(
      workspaceActions: workspaceHandlers(
        nextAvailability: { _, _ in .available },
        previousAvailability: { _, _ in .available }
      )
    )
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let actionIDs = Set(source.rows(context: RootSearchContext.empty).compactMap(\.actionID))

    expectTrue(actionIDs.contains("workspace.create"))
    expectTrue(actionIDs.contains("workspace.next"))
    expectTrue(actionIDs.contains("workspace.previous"))
  }

  @Test
  func resetSessionRestoreIsExcludedFromRootSearchRows() throws {
    let registry = try ActionRegistry.builtIns(
      sessionRestoreDiagnosticActions: SessionRestoreDiagnosticActionHandlers(
        resetSessionRestore: { request, _, _ in
          .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
      )
    )
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let rows = source.rows(context: RootSearchContext.empty)

    expectNotNil(registry.descriptor(for: "diagnostics.reset_session_restore"))
    expectFalse(rows.contains { $0.id == "action:diagnostics.reset_session_restore" })
  }

  private static func descriptor(
    id: ActionID,
    title: String,
    context: ActionContext = .workspace,
    listsInPaletteRoot: Bool = true,
    availability: @escaping ActionAvailabilityEvaluator = { _, _ in .available }
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: title,
      category: .diagnostics,
      context: context,
      payloadSchema: .empty,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: availability,
      listsInPaletteRoot: listsInPaletteRoot,
      handler: { request, _, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) }
    )
  }
}

private func availablePaneHandlers() -> PaneActionHandlers {
  PaneActionHandlers(
    splitRightAvailability: { _, _ in .available },
    splitRight: actionRootSearchPaneUnavailableHandler,
    splitDownAvailability: { _, _ in .available },
    splitDown: actionRootSearchPaneUnavailableHandler,
    closeAvailability: { _, _ in .available },
    close: actionRootSearchPaneUnavailableHandler,
    focusAvailability: { _, _ in .available },
    focus: actionRootSearchPaneUnavailableHandler,
    focusLeftAvailability: { _, _ in .available },
    focusLeft: actionRootSearchPaneUnavailableHandler,
    focusRightAvailability: { _, _ in .available },
    focusRight: actionRootSearchPaneUnavailableHandler,
    focusUpAvailability: { _, _ in .available },
    focusUp: actionRootSearchPaneUnavailableHandler,
    focusDownAvailability: { _, _ in .available },
    focusDown: actionRootSearchPaneUnavailableHandler,
    moveLeftAvailability: { _, _ in .available },
    moveLeft: actionRootSearchPaneUnavailableHandler,
    moveRightAvailability: { _, _ in .available },
    moveRight: actionRootSearchPaneUnavailableHandler,
    moveUpAvailability: { _, _ in .available },
    moveUp: actionRootSearchPaneUnavailableHandler,
    moveDownAvailability: { _, _ in .available },
    moveDown: actionRootSearchPaneUnavailableHandler,
    reorderInSlotAvailability: { _, _ in .available },
    reorderInSlot: actionRootSearchPaneUnavailableHandler,
    moveToSlotAvailability: { _, _ in .available },
    moveToSlot: actionRootSearchPaneUnavailableHandler,
    splitWithPaneAvailability: { _, _ in .available },
    splitWithPane: actionRootSearchPaneUnavailableHandler,
    renameAvailability: { _, _ in .available },
    rename: actionRootSearchPaneUnavailableHandler,
    clearTitleAvailability: { _, _ in .available },
    clearTitle: actionRootSearchPaneUnavailableHandler,
    toggleMaximizeAvailability: { _, _ in .available },
    toggleMaximize: actionRootSearchPaneUnavailableHandler,
    copyIDAvailability: { _, _ in .available },
    copyID: actionRootSearchPaneUnavailableHandler,
    tabNextAvailability: { _, _ in .available },
    tabNext: actionRootSearchPaneUnavailableHandler,
    tabPreviousAvailability: { _, _ in .available },
    tabPrevious: actionRootSearchPaneUnavailableHandler,
    tabGotoAvailability: { _, _ in .available },
    tabGoto: actionRootSearchPaneUnavailableHandler
  )
}

private let actionRootSearchPaneUnavailableHandler: ActionHandler = { _, _, _ in
  .unavailable(
    ActionUnavailable(
      reason: "Pane action not configured for this test.", diagnosticCode: "pane_action_missing")
  )
}

private func workspaceHandlers(
  createAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
  selectAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
  renameAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
  deleteAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
  nextAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
  previousAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available }
) -> WorkspaceActionHandlers {
  WorkspaceActionHandlers(
    createAvailability: createAvailability,
    create: actionRootSearchWorkspaceUnavailableHandler,
    selectAvailability: selectAvailability,
    select: actionRootSearchWorkspaceUnavailableHandler,
    renameAvailability: renameAvailability,
    rename: actionRootSearchWorkspaceUnavailableHandler,
    deleteAvailability: deleteAvailability,
    delete: actionRootSearchWorkspaceUnavailableHandler,
    nextAvailability: nextAvailability,
    next: actionRootSearchWorkspaceUnavailableHandler,
    previousAvailability: previousAvailability,
    previous: actionRootSearchWorkspaceUnavailableHandler
  )
}

private let actionRootSearchWorkspaceUnavailableHandler: ActionHandler = { _, _, _ in
  .unavailable(
    ActionUnavailable(
      reason: "Workspace action not configured for this test.",
      diagnosticCode: "workspace_action_missing"
    ))
}

private func workspaceTabHandlers(
  toggleSnippetsSidebarAvailability: @escaping ActionAvailabilityEvaluator,
  toggleSnippetsSidebar: @escaping ActionHandler,
  toggleFilesSidebarAvailability: @escaping ActionAvailabilityEvaluator,
  toggleFilesSidebar: @escaping ActionHandler,
  toggleGitSidebarAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in
    .unavailable(ActionUnavailable(reason: "Hidden", diagnosticCode: "hidden"))
  },
  toggleGitSidebar: @escaping ActionHandler = { _, _, _ in
    .unavailable(ActionUnavailable(reason: "Hidden", diagnosticCode: "hidden"))
  }
) -> WorkspaceTabActionHandlers {
  WorkspaceTabActionHandlers(
    create: actionRootSearchWorkspaceTabUnavailableHandler,
    select: actionRootSearchWorkspaceTabUnavailableHandler,
    rename: actionRootSearchWorkspaceTabUnavailableHandler,
    close: actionRootSearchWorkspaceTabUnavailableHandler,
    toggleSnippetsSidebarAvailability: toggleSnippetsSidebarAvailability,
    toggleSnippetsSidebar: toggleSnippetsSidebar,
    toggleFilesSidebarAvailability: toggleFilesSidebarAvailability,
    toggleFilesSidebar: toggleFilesSidebar,
    toggleGitSidebarAvailability: toggleGitSidebarAvailability,
    toggleGitSidebar: toggleGitSidebar
  )
}

private let actionRootSearchWorkspaceTabUnavailableHandler: ActionHandler = { _, _, _ in
  .unavailable(
    ActionUnavailable(
      reason: "Workspace tab action not configured for this test.",
      diagnosticCode: "workspace_tab_action_missing"
    ))
}

@MainActor
private func filePreviewHandlers(
  copySelectionAvailability: @escaping @MainActor @Sendable (FilePreviewPaneActionTarget) ->
    ActionAvailability = { _ in .available }
) -> FilePreviewActionHandlers {
  FilePreviewActionHandlers(
    openChooser: { _ in .succeeded },
    createOrFocusPreview: { _, _, _ in .succeeded },
    refresh: { _ in .succeeded },
    copyPath: { _ in .succeeded },
    copySelectionAvailability: copySelectionAvailability,
    copySelection: { _ in .succeeded },
    revealInFinder: { _ in .succeeded },
    openExternally: { _ in .succeeded }
  )
}
