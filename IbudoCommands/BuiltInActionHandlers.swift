import Foundation
import IbudoCore

public struct WorkspaceActionHandlers: Sendable {
  public let createAvailability: ActionAvailabilityEvaluator
  public let create: ActionHandler
  public let createAsync: AsyncActionHandler?
  public let selectAvailability: ActionAvailabilityEvaluator
  public let select: ActionHandler
  public let renameAvailability: ActionAvailabilityEvaluator
  public let rename: ActionHandler
  public let renameAsync: AsyncActionHandler?
  public let deleteAvailability: ActionAvailabilityEvaluator
  public let delete: ActionHandler
  public let deleteAsync: AsyncActionHandler?
  public let nextAvailability: ActionAvailabilityEvaluator
  public let next: ActionHandler
  public let previousAvailability: ActionAvailabilityEvaluator
  public let previous: ActionHandler
  public let openRenameModalAvailability: ActionAvailabilityEvaluator
  public let openRenameModal: ActionHandler
  public let revealPaneAvailability: ActionAvailabilityEvaluator
  public let revealPane: ActionHandler
  public let revealNextAttentionAvailability: ActionAvailabilityEvaluator
  public let revealNextAttention: ActionHandler
  public let focusSidebarAvailability: ActionAvailabilityEvaluator
  public let focusSidebar: ActionHandler

  public init(
    createAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    create: @escaping ActionHandler,
    createAsync: AsyncActionHandler? = nil,
    selectAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    select: @escaping ActionHandler,
    renameAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    rename: @escaping ActionHandler,
    renameAsync: AsyncActionHandler? = nil,
    deleteAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    delete: @escaping ActionHandler,
    deleteAsync: AsyncActionHandler? = nil,
    nextAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    next: @escaping ActionHandler,
    previousAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    previous: @escaping ActionHandler,
    openRenameModalAvailability: ActionAvailabilityEvaluator? = nil,
    openRenameModal: ActionHandler? = nil,
    revealPaneAvailability: ActionAvailabilityEvaluator? = nil,
    revealPane: ActionHandler? = nil,
    revealNextAttentionAvailability: ActionAvailabilityEvaluator? = nil,
    revealNextAttention: ActionHandler? = nil,
    focusSidebarAvailability: ActionAvailabilityEvaluator? = nil,
    focusSidebar: ActionHandler? = nil
  ) {
    self.revealPaneAvailability = revealPaneAvailability ?? Self.unavailableAvailability
    self.revealPane = revealPane ?? Self.unavailableHandler
    self.revealNextAttentionAvailability =
      revealNextAttentionAvailability ?? Self.unavailableAvailability
    self.revealNextAttention = revealNextAttention ?? Self.unavailableHandler
    self.focusSidebarAvailability = focusSidebarAvailability ?? Self.unavailableAvailability
    self.focusSidebar = focusSidebar ?? Self.unavailableHandler
    self.openRenameModalAvailability = openRenameModalAvailability ?? Self.unavailableAvailability
    self.openRenameModal = openRenameModal ?? Self.unavailableHandler
    self.createAvailability = createAvailability
    self.create = create
    self.createAsync = createAsync
    self.selectAvailability = selectAvailability
    self.select = select
    self.renameAvailability = renameAvailability
    self.rename = rename
    self.renameAsync = renameAsync
    self.deleteAvailability = deleteAvailability
    self.delete = delete
    self.deleteAsync = deleteAsync
    self.nextAvailability = nextAvailability
    self.next = next
    self.previousAvailability = previousAvailability
    self.previous = previous
  }

  public static let unavailable = WorkspaceActionHandlers(
    createAvailability: unavailableAvailability,
    create: unavailableHandler,
    selectAvailability: unavailableAvailability,
    select: unavailableHandler,
    renameAvailability: unavailableAvailability,
    rename: unavailableHandler,
    deleteAvailability: unavailableAvailability,
    delete: unavailableHandler,
    nextAvailability: unavailableAvailability,
    next: unavailableHandler,
    previousAvailability: unavailableAvailability,
    previous: unavailableHandler
  )

  private static let unavailableAvailability: ActionAvailabilityEvaluator = { request, _ in
    .unavailable(
      ActionUnavailable(
        reason: "Workspace runtime is not available for \(request.id.rawValue).",
        diagnosticCode: "missing_workspace_runtime"
      ))
  }

  private static let unavailableHandler: ActionHandler = { request, _, _ in
    .unavailable(
      ActionUnavailable(
        reason: "Workspace runtime is not available for \(request.id.rawValue).",
        diagnosticCode: "missing_workspace_runtime"
      ))
  }
}

public struct WorkspaceTabActionHandlers: Sendable {
  public let create: ActionHandler
  public let createAsync: AsyncActionHandler?
  public let select: ActionHandler
  public let rename: ActionHandler
  public let renameAsync: AsyncActionHandler?
  public let openRenameModal: ActionHandler
  public let clearTitle: ActionHandler
  public let clearTitleAsync: AsyncActionHandler?
  public let closeAvailability: ActionAvailabilityEvaluator
  public let close: ActionHandler
  public let closeAsync: AsyncActionHandler?
  public let reorderAvailability: ActionAvailabilityEvaluator
  public let reorder: ActionHandler
  public let reorderAsync: AsyncActionHandler?
  /// Left or right, by the action's ID.
  public let moveAvailability: ActionAvailabilityEvaluator
  public let move: ActionHandler
  public let moveAsync: AsyncActionHandler?
  public let toggleSnippetsSidebarAvailability: ActionAvailabilityEvaluator
  public let toggleSnippetsSidebar: ActionHandler
  public let toggleFilesSidebarAvailability: ActionAvailabilityEvaluator
  public let toggleFilesSidebar: ActionHandler
  public let toggleGitSidebarAvailability: ActionAvailabilityEvaluator
  public let toggleGitSidebar: ActionHandler
  public let activitySidebarAvailability: ActionAvailabilityEvaluator
  public let toggleActivitySidebar: ActionHandler
  public let showActivitySidebar: ActionHandler
  public let toggleSSHSidebarAvailability: ActionAvailabilityEvaluator
  public let toggleSSHSidebar: ActionHandler
  public let togglePortsSidebarAvailability: ActionAvailabilityEvaluator
  public let togglePortsSidebar: ActionHandler

  public init(
    create: @escaping ActionHandler,
    select: @escaping ActionHandler,
    rename: @escaping ActionHandler,
    close: @escaping ActionHandler
  ) {
    self.init(
      create: create,
      select: select,
      rename: rename,
      close: close,
      toggleSnippetsSidebarAvailability: Self.unavailableAvailability,
      toggleSnippetsSidebar: Self.unavailableHandler,
      toggleFilesSidebarAvailability: Self.unavailableAvailability,
      toggleFilesSidebar: Self.unavailableHandler,
      toggleGitSidebarAvailability: Self.unavailableAvailability,
      toggleGitSidebar: Self.unavailableHandler
    )
  }

  public init(
    create: @escaping ActionHandler,
    select: @escaping ActionHandler,
    rename: @escaping ActionHandler,
    close: @escaping ActionHandler,
    createAsync: AsyncActionHandler? = nil,
    renameAsync: AsyncActionHandler? = nil,
    openRenameModal: ActionHandler? = nil,
    clearTitle: ActionHandler? = nil,
    clearTitleAsync: AsyncActionHandler? = nil,
    closeAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    closeAsync: AsyncActionHandler? = nil,
    reorderAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    reorder: @escaping ActionHandler = { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab runtime is not available yet.",
          diagnosticCode: "missing_workspace_tab_runtime"))
    },
    reorderAsync: AsyncActionHandler? = nil,
    moveAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    move: ActionHandler? = nil,
    moveAsync: AsyncActionHandler? = nil,
    toggleSnippetsSidebarAvailability: @escaping ActionAvailabilityEvaluator,
    toggleSnippetsSidebar: @escaping ActionHandler,
    toggleFilesSidebarAvailability: @escaping ActionAvailabilityEvaluator,
    toggleFilesSidebar: @escaping ActionHandler,
    toggleGitSidebarAvailability: @escaping ActionAvailabilityEvaluator,
    toggleGitSidebar: @escaping ActionHandler,
    activitySidebarAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab runtime is not available yet.",
          diagnosticCode: "missing_workspace_tab_runtime"))
    },
    toggleActivitySidebar: @escaping ActionHandler = { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab runtime is not available yet.",
          diagnosticCode: "missing_workspace_tab_runtime"))
    },
    showActivitySidebar: @escaping ActionHandler = { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab runtime is not available yet.",
          diagnosticCode: "missing_workspace_tab_runtime"))
    },
    toggleSSHSidebarAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab runtime is not available yet.",
          diagnosticCode: "missing_workspace_tab_runtime"
        )
      )
    },
    toggleSSHSidebar: @escaping ActionHandler = { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab runtime is not available yet.",
          diagnosticCode: "missing_workspace_tab_runtime"
        )
      )
    },
    togglePortsSidebarAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab runtime is not available yet.",
          diagnosticCode: "missing_workspace_tab_runtime"
        )
      )
    },
    togglePortsSidebar: @escaping ActionHandler = { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab runtime is not available yet.",
          diagnosticCode: "missing_workspace_tab_runtime"
        )
      )
    }
  ) {
    self.create = create
    self.createAsync = createAsync
    self.select = select
    self.rename = rename
    self.renameAsync = renameAsync
    self.openRenameModal = openRenameModal ?? Self.unavailableHandler
    self.clearTitle = clearTitle ?? Self.unavailableHandler
    self.clearTitleAsync = clearTitleAsync
    self.closeAvailability = closeAvailability
    self.close = close
    self.closeAsync = closeAsync
    self.reorderAvailability = reorderAvailability
    self.reorder = reorder
    self.reorderAsync = reorderAsync
    self.moveAvailability = moveAvailability
    self.move = move ?? Self.unavailableHandler
    self.moveAsync = moveAsync
    self.toggleSnippetsSidebarAvailability = toggleSnippetsSidebarAvailability
    self.toggleSnippetsSidebar = toggleSnippetsSidebar
    self.toggleFilesSidebarAvailability = toggleFilesSidebarAvailability
    self.toggleFilesSidebar = toggleFilesSidebar
    self.toggleGitSidebarAvailability = toggleGitSidebarAvailability
    self.toggleGitSidebar = toggleGitSidebar
    self.activitySidebarAvailability = activitySidebarAvailability
    self.toggleActivitySidebar = toggleActivitySidebar
    self.showActivitySidebar = showActivitySidebar
    self.toggleSSHSidebarAvailability = toggleSSHSidebarAvailability
    self.toggleSSHSidebar = toggleSSHSidebar
    self.togglePortsSidebarAvailability = togglePortsSidebarAvailability
    self.togglePortsSidebar = togglePortsSidebar
  }

  public static let unavailable = WorkspaceTabActionHandlers(
    create: unavailableHandler,
    select: unavailableHandler,
    rename: unavailableHandler,
    close: unavailableHandler,
    toggleSnippetsSidebarAvailability: unavailableAvailability,
    toggleSnippetsSidebar: unavailableHandler,
    toggleFilesSidebarAvailability: unavailableAvailability,
    toggleFilesSidebar: unavailableHandler,
    toggleGitSidebarAvailability: unavailableAvailability,
    toggleGitSidebar: unavailableHandler,
    toggleSSHSidebarAvailability: unavailableAvailability,
    toggleSSHSidebar: unavailableHandler
  )

  private static let unavailableAvailability: ActionAvailabilityEvaluator = { _, _ in
    .unavailable(unavailableRuntime())
  }

  private static let unavailableHandler: ActionHandler = { _, _, _ in
    .unavailable(unavailableRuntime())
  }

  private static func unavailableRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Workspace tab runtime is not available yet.",
      diagnosticCode: "missing_workspace_tab_runtime"
    )
  }
}

public struct SessionRestoreDiagnosticActionHandlers: Sendable {
  public let resetSessionRestore: ActionHandler

  public let resetAsync: AsyncActionHandler?

  public init(resetSessionRestore: @escaping ActionHandler, resetAsync: AsyncActionHandler? = nil) {
    self.resetSessionRestore = resetSessionRestore
    self.resetAsync = resetAsync
  }

  public static let unavailable = SessionRestoreDiagnosticActionHandlers(
    resetSessionRestore: { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Session restore diagnostics are not available yet.",
          diagnosticCode: "missing_session_restore_diagnostics"
        ))
    }
  )
}
