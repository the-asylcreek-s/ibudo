import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct SnippetActionSwiftPMTests {
  @Test
  func snippetDescriptorsDeclareContextsPayloadsAndConfirmation() throws {
    let registry = try ActionRegistry.builtIns(snippetActions: Self.actions())

    let paste = try #require(registry.descriptor(for: "snippet.paste"))
    expectEqual(paste.title, "Paste Snippet")
    expectEqual(paste.category, .snippets)
    expectEqual(paste.context, .workspace)
    expectEqual(paste.payloadSchema, Self.schema(["snippet_id"]))
    expectFalse(paste.requiresConfirmation)

    let copy = try #require(registry.descriptor(for: "snippet.copy"))
    expectEqual(copy.title, "Copy Snippet")
    expectEqual(copy.category, .snippets)
    expectEqual(copy.context, .workspace)
    expectEqual(copy.payloadSchema, Self.schema(["snippet_id"]))

    let create = try #require(registry.descriptor(for: "snippet.create"))
    expectEqual(create.title, "Create Snippet")
    expectEqual(create.category, .snippets)
    expectEqual(create.context, .snippetsPanel)
    expectEqual(create.payloadSchema, Self.schema(["body", "title"]))

    let openCreateModal = try #require(registry.descriptor(for: "snippets.open_create_modal"))
    expectEqual(openCreateModal.title, "Create Snippet")
    expectEqual(openCreateModal.category, .snippets)
    expectEqual(openCreateModal.context, .workspaceTab)
    expectEqual(openCreateModal.payloadSchema, .empty)
    expectTrue(openCreateModal.sideEffects.isEmpty)
    expectFalse(openCreateModal.requiresConfirmation)

    let edit = try #require(registry.descriptor(for: "snippet.edit"))
    expectEqual(edit.title, "Edit Snippet")
    expectEqual(edit.category, .snippets)
    expectEqual(edit.context, .workspace)
    expectEqual(edit.payloadSchema, Self.schema(["snippet_id"]))

    let update = try #require(registry.descriptor(for: "snippet.update"))
    expectEqual(update.title, "Update Snippet")
    expectEqual(update.category, .snippets)
    expectEqual(update.context, .snippetsPanel)
    expectEqual(update.payloadSchema, Self.schema(["body", "snippet_id", "title"]))

    let delete = try #require(registry.descriptor(for: "snippet.delete"))
    expectEqual(delete.title, "Delete Snippet")
    expectEqual(delete.category, .snippets)
    expectEqual(delete.context, .snippetsPanel)
    expectEqual(delete.payloadSchema, Self.schema(["snippet_id"]))
    expectTrue(delete.requiresConfirmation)
    expectEqual(
      delete.confirmationPrompt,
      ActionConfirmationPrompt(
        id: SnippetActionHandlers.deleteConfirmationID,
        title: "Delete Snippet",
        message: "Delete this snippet?",
        destructive: true
      ))
  }

  @Test
  func workspaceTabToggleSnippetsSidebarIsRegistered() throws {
    let descriptor = try #require(
      try ActionRegistry.builtIns().descriptor(for: "workspace_tab.toggle_snippets_sidebar"))

    expectEqual(descriptor.title, "Toggle Snippets Sidebar")
    expectEqual(descriptor.category, .workspaceTab)
    expectEqual(descriptor.context, .workspaceTab)
    expectEqual(descriptor.payloadSchema, .empty)
    expectTrue(descriptor.sideEffects.contains(.mutatesSession))
    expectFalse(descriptor.requiresConfirmation)
  }

  @Test
  func workspaceTabToggleFilesSidebarIsRegistered() throws {
    let descriptor = try #require(
      try ActionRegistry.builtIns().descriptor(for: "workspace_tab.toggle_files_sidebar"))

    expectEqual(descriptor.title, "Toggle Files Sidebar")
    expectEqual(descriptor.category, .workspaceTab)
    expectEqual(descriptor.context, .workspaceTab)
    expectEqual(descriptor.payloadSchema, .empty)
    expectTrue(descriptor.sideEffects.contains(.mutatesSession))
    expectFalse(descriptor.requiresConfirmation)
  }

  @Test
  func workspaceTabToggleGitSidebarIsRegistered() throws {
    let descriptor = try #require(
      try ActionRegistry.builtIns().descriptor(for: "workspace_tab.toggle_git_sidebar"))

    expectEqual(descriptor.title, "Toggle Git Sidebar")
    expectEqual(descriptor.category, .workspaceTab)
    expectEqual(descriptor.context, .workspaceTab)
    expectEqual(descriptor.payloadSchema, .empty)
    expectTrue(descriptor.sideEffects.contains(.mutatesSession))
    expectFalse(descriptor.requiresConfirmation)
  }

  @Test
  func defaultToggleSnippetsSidebarIsUnavailableUntilRuntimeIsInjected() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let request = ActionRequest(id: "workspace_tab.toggle_snippets_sidebar")
    let unavailable = ActionUnavailable(
      reason: "Workspace tab runtime is not available yet.",
      diagnosticCode: "missing_workspace_tab_runtime"
    )

    expectEqual(
      dispatcher.availability(request, context: ActionContextSnapshot()),
      .unavailable(unavailable)
    )
    expectEqual(
      dispatcher.dispatch(request, context: ActionContextSnapshot()),
      .unavailable(unavailable)
    )
  }

  @Test
  func defaultToggleFilesSidebarIsUnavailableUntilRuntimeIsInjected() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let request = ActionRequest(id: "workspace_tab.toggle_files_sidebar")
    let unavailable = ActionUnavailable(
      reason: "Workspace tab runtime is not available yet.",
      diagnosticCode: "missing_workspace_tab_runtime"
    )

    expectEqual(
      dispatcher.availability(request, context: ActionContextSnapshot()),
      .unavailable(unavailable)
    )
    expectEqual(
      dispatcher.dispatch(request, context: ActionContextSnapshot()),
      .unavailable(unavailable)
    )
  }

  @Test
  func defaultToggleGitSidebarIsUnavailableUntilRuntimeIsInjected() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let request = ActionRequest(id: "workspace_tab.toggle_git_sidebar")
    let unavailable = ActionUnavailable(
      reason: "Workspace tab runtime is not available yet.",
      diagnosticCode: "missing_workspace_tab_runtime"
    )

    expectEqual(
      dispatcher.availability(request, context: ActionContextSnapshot()),
      .unavailable(unavailable)
    )
    expectEqual(
      dispatcher.dispatch(request, context: ActionContextSnapshot()),
      .unavailable(unavailable)
    )
  }

  @Test
  func injectedToggleSnippetsSidebarHandlerCanDispatch() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        workspaceTabActions: Self.workspaceTabActions(
          toggleSnippetsSidebarAvailability: { _, _ in .available },
          toggleSnippetsSidebar: { request, _, _ in
            .succeeded(ActionDispatchReceipt(actionID: request.id))
          },
          toggleFilesSidebarAvailability: { _, _ in .available },
          toggleFilesSidebar: { request, _, _ in
            .succeeded(ActionDispatchReceipt(actionID: request.id))
          }
        )))
    let request = ActionRequest(id: "workspace_tab.toggle_snippets_sidebar")

    expectEqual(dispatcher.availability(request, context: ActionContextSnapshot()), .available)
    expectEqual(
      dispatcher.dispatch(request, context: ActionContextSnapshot()),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_snippets_sidebar"))
    )
  }

  @Test
  func injectedToggleFilesSidebarHandlerCanDispatch() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        workspaceTabActions: Self.workspaceTabActions(
          toggleSnippetsSidebarAvailability: { _, _ in .available },
          toggleSnippetsSidebar: { request, _, _ in
            .succeeded(ActionDispatchReceipt(actionID: request.id))
          },
          toggleFilesSidebarAvailability: { _, _ in .available },
          toggleFilesSidebar: { request, _, _ in
            .succeeded(ActionDispatchReceipt(actionID: request.id))
          }
        )))
    let request = ActionRequest(id: "workspace_tab.toggle_files_sidebar")

    expectEqual(dispatcher.availability(request, context: ActionContextSnapshot()), .available)
    expectEqual(
      dispatcher.dispatch(request, context: ActionContextSnapshot()),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_files_sidebar"))
    )
  }

  @Test
  func injectedToggleGitSidebarHandlerCanDispatch() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        workspaceTabActions: Self.workspaceTabActions(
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
          }
        )))
    let request = ActionRequest(id: "workspace_tab.toggle_git_sidebar")

    expectEqual(dispatcher.availability(request, context: ActionContextSnapshot()), .available)
    expectEqual(
      dispatcher.dispatch(request, context: ActionContextSnapshot()),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_git_sidebar"))
    )
  }

  @Test
  func openCreateModalDispatchesPayloadFreeIntent() throws {
    let recorder = CreateModalRecorder()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        snippetActions: Self.actions(openCreateModal: {
          recorder.openCount += 1
        })))
    let request = ActionRequest(id: "snippets.open_create_modal")

    expectEqual(dispatcher.availability(request, context: ActionContextSnapshot()), .available)
    expectEqual(
      dispatcher.dispatch(request, context: ActionContextSnapshot()),
      .succeeded(ActionDispatchReceipt(actionID: "snippets.open_create_modal"))
    )
    expectEqual(recorder.openCount, 1)
  }

  @Test
  func snippetPayloadValidationRejectsMissingRequiredFields() throws {
    let registry = try ActionRegistry.builtIns(snippetActions: Self.actions())

    Self.assertInvalid(
      registry.validate(ActionRequest(id: "snippet.paste")),
      .missingRequiredPayload(actionID: "snippet.paste", key: "snippet_id")
    )
    Self.assertInvalid(
      registry.validate(ActionRequest(id: "snippet.create", payload: ["title": .string("Name")])),
      .missingRequiredPayload(actionID: "snippet.create", key: "body")
    )
    Self.assertInvalid(
      registry.validate(
        ActionRequest(id: "snippet.update", payload: ["snippet_id": .string("snippet-1")])
      ),
      .missingRequiredPayload(actionID: "snippet.update", key: "body")
    )
  }

  @Test
  func defaultSnippetActionsAreUnavailableUntilRuntimeIsInjected() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let unavailable = ActionUnavailable(
      reason: "Snippet runtime is not available.",
      diagnosticCode: "missing_snippet_runtime"
    )

    let requests: [ActionRequest] = [
      ActionRequest(id: "snippet.paste", payload: ["snippet_id": .string("snippet-1")]),
      ActionRequest(id: "snippet.copy", payload: ["snippet_id": .string("snippet-1")]),
      ActionRequest(
        id: "snippet.create",
        payload: ["title": .string("Deploy"), "body": .string("echo deploy")]
      ),
      ActionRequest(id: "snippets.open_create_modal"),
      ActionRequest(id: "snippet.edit", payload: ["snippet_id": .string("snippet-1")]),
      ActionRequest(
        id: "snippet.update",
        payload: [
          "snippet_id": .string("snippet-1"),
          "title": .string("Deploy"),
          "body": .string("echo deploy"),
        ]
      ),
      ActionRequest(id: "snippet.delete", payload: ["snippet_id": .string("snippet-1")]),
    ]

    for request in requests {
      expectEqual(
        dispatcher.availability(request, context: Self.snippetsPanelContext()),
        .unavailable(unavailable),
        "\(request.id.rawValue) should be unavailable before snippet runtime injection"
      )

      expectEqual(
        dispatcher.dispatch(
          request,
          context: Self.snippetsPanelContext(),
          confirmation: .confirmed(SnippetActionHandlers.deleteConfirmationID)
        ),
        .unavailable(unavailable),
        "\(request.id.rawValue) should not dispatch before snippet runtime injection"
      )
    }
  }

  @Test
  func pasteAvailabilityRequiresTerminalLikeTarget() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(snippetActions: Self.actions()))
    let request = ActionRequest(id: "snippet.paste", payload: ["snippet_id": .string("snippet-1")])

    expectEqual(
      dispatcher.availability(request, context: Self.context(kind: .terminal)),
      .available
    )
    expectEqual(
      dispatcher.availability(request, context: Self.context(kind: .sshTerminal)),
      .available
    )

    for context in [
      ActionContextSnapshot(),
      Self.context(kind: .browser),
      Self.context(kind: .filePreview),
      Self.context(kind: .changes),
      Self.context(kind: .capturedPanel),
      ActionContextSnapshot(activePanelMode: .snippets),
    ] {
      expectEqual(
        dispatcher.availability(request, context: context),
        .unavailable(
          ActionUnavailable(
            reason: "Snippet paste requires a terminal-like target pane.",
            diagnosticCode: "missing_terminal_like_target"
          ))
      )
    }
  }

  @Test
  func pasteDispatchesSnippetBodyToFocusedTerminal() throws {
    let recorder = PasteRecorder()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        snippetActions: Self.actions(
          pasteSnippet: { paneID, body in
            recorder.events.append((paneID, body))
            return .succeeded
          }
        )))

    let result = dispatcher.dispatch(
      ActionRequest(id: "snippet.paste", payload: ["snippet_id": .string("snippet-1")]),
      context: Self.context(kind: .terminal)
    )

    expectEqual(result, .succeeded(ActionDispatchReceipt(actionID: "snippet.paste")))
    expectEqual(recorder.events.first?.0, "pane-1")
    expectEqual(recorder.events.first?.1, "echo deploy")
  }

  @Test
  func pasteDispatchesSnippetBodyToSSHTerminal() throws {
    let recorder = PasteRecorder()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        snippetActions: Self.actions(
          pasteSnippet: { paneID, body in
            recorder.events.append((paneID, body))
            return .succeeded
          }
        )))

    let result = dispatcher.dispatch(
      ActionRequest(id: "snippet.paste", payload: ["snippet_id": .string("snippet-1")]),
      context: Self.context(kind: .sshTerminal)
    )

    expectEqual(result, .succeeded(ActionDispatchReceipt(actionID: "snippet.paste")))
    expectEqual(recorder.events.first?.0, "pane-1")
    expectEqual(recorder.events.first?.1, "echo deploy")
  }

  @Test
  func pasteUnavailableForMissingSnippetAndTerminalDeliveryUnavailable() throws {
    let missingDispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        snippetActions: Self.actions(snippet: { _ in nil })
      ))

    expectEqual(
      missingDispatcher.dispatch(
        ActionRequest(id: "snippet.paste", payload: ["snippet_id": .string("missing")]),
        context: Self.context(kind: .terminal)
      ),
      .unavailable(
        ActionUnavailable(
          reason: "Snippet is no longer available.",
          diagnosticCode: "missing_snippet"
        )
      )
    )

    let unavailable = ActionUnavailable(
      reason: "Terminal delivery is unavailable.",
      diagnosticCode: "terminal_delivery_unavailable"
    )
    let terminalDispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        snippetActions: Self.actions(pasteSnippet: { _, _ in .unavailable(unavailable) })
      ))

    expectEqual(
      terminalDispatcher.dispatch(
        ActionRequest(id: "snippet.paste", payload: ["snippet_id": .string("snippet-1")]),
        context: Self.context(kind: .terminal)
      ),
      .unavailable(unavailable)
    )
  }

  @Test
  func snippetActionsSurfaceValidationStorageCopyAndTerminalFailures() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(snippetActions: Self.actions()))

    expectEqual(
      dispatcher.dispatch(
        ActionRequest(
          id: "snippet.create",
          payload: ["title": .string("  \n"), "body": .string("echo hi")]
        ),
        context: ActionContextSnapshot(activePanelMode: .snippets)
      ).failureDiagnosticCode,
      "snippet_validation_failed"
    )

    let storageDispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        snippetActions: Self.actions(snippet: { _ in throw SnippetActionTestError.storage })
      ))
    expectEqual(
      storageDispatcher.dispatch(
        ActionRequest(id: "snippet.copy", payload: ["snippet_id": .string("snippet-1")]),
        context: ActionContextSnapshot()
      ).failureDiagnosticCode,
      "snippet_storage_failed"
    )

    let copyDispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        snippetActions: Self.actions(copyBody: { _ in throw SnippetActionTestError.copy })
      ))
    expectEqual(
      copyDispatcher.dispatch(
        ActionRequest(id: "snippet.copy", payload: ["snippet_id": .string("snippet-1")]),
        context: ActionContextSnapshot()
      ).failureDiagnosticCode,
      "snippet_copy_failed"
    )

    let terminalDispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        snippetActions: Self.actions(
          pasteSnippet: { _, _ in
            .failed(
              ActionDispatchFailure(
                message: "Terminal paste failed.",
                diagnostic: ActionDispatchDiagnostic(
                  actionID: "snippet.paste",
                  domain: .system,
                  severity: .error,
                  recovery: .retryable,
                  message: "Terminal paste failed.",
                  diagnosticCode: "terminal_paste_failed"
                )
              ))
          }
        )
      ))
    expectEqual(
      terminalDispatcher.dispatch(
        ActionRequest(id: "snippet.paste", payload: ["snippet_id": .string("snippet-1")]),
        context: Self.context(kind: .terminal)
      ).failureDiagnosticCode,
      "terminal_paste_failed"
    )
  }

  @Test
  func deleteRequiresStableConfirmationBeforeDeletingSnippet() throws {
    let recorder = DeleteRecorder()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        snippetActions: Self.actions(
          delete: { id in
            recorder.deletedIDs.append(id)
            return true
          }
        )))
    let request = ActionRequest(
      id: "snippet.delete",
      payload: ["snippet_id": .string("snippet-1")]
    )

    let missingConfirmation = dispatcher.dispatch(request, context: Self.snippetsPanelContext())
    expectEqual(
      missingConfirmation,
      .requiresConfirmation(
        ActionConfirmationPrompt(
          id: SnippetActionHandlers.deleteConfirmationID,
          title: "Delete Snippet",
          message: "Delete this snippet?",
          destructive: true
        ))
    )
    expectTrue(recorder.deletedIDs.isEmpty)

    for confirmation in [
      ActionDispatchConfirmation.confirmed(""),
      ActionDispatchConfirmation.confirmed("wrong-delete-id"),
    ] {
      let result = dispatcher.dispatch(
        request,
        context: Self.snippetsPanelContext(),
        confirmation: confirmation
      )

      expectEqual(result.failureDiagnosticCode, "invalid_snippet_delete_confirmation")
      expectTrue(recorder.deletedIDs.isEmpty)
    }

    let result = dispatcher.dispatch(
      request,
      context: Self.snippetsPanelContext(),
      confirmation: .confirmed(SnippetActionHandlers.deleteConfirmationID)
    )

    expectEqual(result, .succeeded(ActionDispatchReceipt(actionID: "snippet.delete")))
    expectEqual(recorder.deletedIDs, ["snippet-1"])
  }

  private static func actions(
    snippet: @escaping @Sendable (SnippetID) throws -> Snippet? = { _ in try Self.snippet() },
    pasteSnippet: @escaping @Sendable (PaneContentID, String) -> SnippetTerminalPasteResult = {
      _, _ in .succeeded
    },
    copyBody: @escaping @Sendable (String) throws -> Void = { _ in },
    openCreateModal: @escaping @Sendable () throws -> Void = {},
    delete: @escaping @Sendable (SnippetID) throws -> Bool = { _ in true }
  ) -> SnippetActionHandlers {
    SnippetActionHandlers(
      snippet: snippet,
      create: { draft in try Self.snippet(title: draft.title, body: draft.body) },
      openCreateModal: openCreateModal,
      edit: { _ in },
      update: { id, draft in try Self.snippet(id: id, title: draft.title, body: draft.body) },
      delete: delete,
      copyBody: copyBody,
      pasteSnippet: pasteSnippet
    )
  }

  private static func workspaceTabActions(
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
      create: unavailableWorkspaceTabHandler,
      select: unavailableWorkspaceTabHandler,
      rename: unavailableWorkspaceTabHandler,
      close: unavailableWorkspaceTabHandler,
      toggleSnippetsSidebarAvailability: toggleSnippetsSidebarAvailability,
      toggleSnippetsSidebar: toggleSnippetsSidebar,
      toggleFilesSidebarAvailability: toggleFilesSidebarAvailability,
      toggleFilesSidebar: toggleFilesSidebar,
      toggleGitSidebarAvailability: toggleGitSidebarAvailability,
      toggleGitSidebar: toggleGitSidebar
    )
  }

  private static func snippet(
    id: SnippetID = "snippet-1",
    title: String = "Deploy",
    body: String = "echo deploy"
  ) throws -> Snippet {
    try Snippet(
      id: id,
      title: title,
      body: body,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
  }

  private static func schema(_ keys: [String]) -> ActionPayloadSchema {
    ActionPayloadSchema(
      fields: Dictionary(uniqueKeysWithValues: keys.map { ($0, ActionPayloadField(.string)) })
    )
  }

  private static func context(kind: PaneKind) -> ActionContextSnapshot {
    ActionContextSnapshot(
      deliveryTargetPane: PaneActionContext(id: "pane-1", index: 0, kind: kind, title: kind.rawValue)
    )
  }

  private static func snippetsPanelContext() -> ActionContextSnapshot {
    ActionContextSnapshot(activePanelMode: .snippets)
  }

  private static func assertInvalid(
    _ result: ActionRequestValidationResult,
    _ expected: ActionRequestValidationFailure
  ) {
    switch result {
    case .valid:
      Issue.record("Expected invalid action request")
    case .invalid(let failure):
      expectEqual(failure, expected)
    }
  }
}

private final class PasteRecorder: @unchecked Sendable {
  var events: [(PaneContentID, String)] = []
}

private final class DeleteRecorder: @unchecked Sendable {
  var deletedIDs: [SnippetID] = []
}

private final class CreateModalRecorder: @unchecked Sendable {
  var openCount = 0
}

private let unavailableWorkspaceTabHandler: ActionHandler = { _, _, _ in
  .unavailable(
    ActionUnavailable(
      reason: "Workspace tab action not configured for this test.",
      diagnosticCode: "workspace_tab_action_missing"
    ))
}

private enum SnippetActionTestError: Error {
  case storage
  case copy
}

extension ActionDispatchResult {
  fileprivate var failureDiagnosticCode: String? {
    guard case .failed(let failure) = self else {
      return nil
    }
    return failure.diagnostic.diagnosticCode
  }
}
