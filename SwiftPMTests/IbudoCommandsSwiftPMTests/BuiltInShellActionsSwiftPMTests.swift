import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct BuiltInShellActionsSwiftPMTests {
  @Test
  func openCommandPaletteRunsInjectedShellHandler() throws {
    let probe = OpenPaletteProbe()
    let registry = try ActionRegistry.builtIns(
      shellActions: ShellActionHandlers(
        openCommandPalette: { _ in
          probe.open()
          return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
        },
        copyActionContext: { _ in
          .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
        }
      ))

    let result = ActionDispatcher(registry: registry).dispatch(
      ActionRequest(id: "command_palette.open"),
      context: ActionContextSnapshot()
    )

    expectEqual(result, .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")))
    expectTrue(probe.didOpen)
  }

  @Test
  func copyActionContextRunsInjectedShellHandler() throws {
    let probe = CopyContextProbe()
    let registry = try ActionRegistry.builtIns(
      shellActions: ShellActionHandlers(
        openCommandPalette: { _ in
          .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
        },
        copyActionContext: { context in
          probe.copy(context)
          return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
        }
      ))

    let context = ActionContextSnapshot(focusedWindowID: "window-1")
    let result = ActionDispatcher(registry: registry).dispatch(
      ActionRequest(id: "diagnostics.copy_action_context"),
      context: context
    )

    expectEqual(
      result, .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context")))
    expectEqual(probe.copiedContext?.focusedWindowID, "window-1")
  }

  @Test
  func copyActionContextIsUnavailableWithoutShellHandler() throws {
    let descriptor = try #require(
      try ActionRegistry.builtIns().descriptor(for: "diagnostics.copy_action_context"))

    expectEqual(
      descriptor.availability(ActionRequest(id: descriptor.id), ActionContextSnapshot()),
      .unavailable(
        ActionUnavailable(
          reason: "Action context copying is not available yet.",
          diagnosticCode: "missing_action_context_copy"
        ))
    )
  }

  @Test
  func actionContextFormattingIsBounded() {
    let text = ShellActionContextFormatter.format(
      ActionContextSnapshot(focusedWindowID: "window-1"))

    expectTrue(text.contains("window: present=true"))
    expectLessThan(text.count, 4_000)
  }

  @Test
  func actionContextFormattingIncludesWorkspaceContext() {
    let context = ActionContextSnapshot(
      workspace: WorkspaceActionContext(id: "workspace-1", index: 2, name: "Feature")
    )

    let text = ShellActionContextFormatter.format(context)

    expectTrue(text.contains("workspace:"))
    expectFalse(text.contains("workspace-1"))
    expectTrue(text.contains("workspace: present=true"))
    expectFalse(text.contains("Feature"))
  }

  @Test
  func actionContextFormattingIncludesBoundedTmuxDiagnostics() {
    let longPath = "/repo/" + String(repeating: "x", count: 400)
    let context = ActionContextSnapshot(
      deliveryTargetPane: PaneActionContext(
        id: "pane-1",
        index: 0,
        kind: .terminal,
        title: "Terminal",
        resolvedTerminalContext: ResolvedTerminalContextSnapshot(
          workspaceID: "workspace-1",
          workspaceTabID: "tab-1",
          paneContentID: "pane-1",
          paneKind: .terminal,
          resolvedAt: Date(timeIntervalSince1970: 1),
          providerStatuses: [.init(kind: .tmux, status: .available)],
          tmux: TmuxTerminalContextProviderSnapshot(
            status: .available,
            activeSessionID: "$1",
            activeWindowID: "@2",
            activePaneID: "%3",
            activePaneCWD: longPath,
            activePaneCurrentCommand: "zsh",
            activePanePID: 4321,
            toolContext: TerminalToolContextSnapshot(
              providerKind: .tmux,
              displayName: "tmux",
              displayDetails: ["tmux_client_identity_unavailable"]
            )
          )
        )
      )
    )

    let text = ShellActionContextFormatter.format(context)

    expectTrue(text.contains("provider: tmux status=available"))
    expectFalse(text.contains("active_session=$1"))
    expectFalse(text.contains("active_window=@2"))
    expectFalse(text.contains("active_pane=%3"))
    expectFalse(text.contains("current_command=zsh"))
    expectFalse(text.contains("pane_pid=4321"))
    expectFalse(text.contains("diagnostics=tmux_client_identity_unavailable"))
    expectFalse(text.contains(String(longPath.prefix(TerminalContextProviderDetailLimits.maxStringLength))))
    expectFalse(text.contains(longPath))
  }

  @Test
  func actionContextFormattingDoesNotExposeFullRepoRoot() {
    let context = ActionContextSnapshot(
      repo: RepoActionContext(
        root: "/Users/asyl/private/client/project-secret",
        branch: "feature/tmux",
        hasStagedChanges: true,
        hasUnstagedChanges: false
      )
    )

    let text = ShellActionContextFormatter.format(context)

    expectTrue(text.contains("repo: present=true"))
    expectFalse(text.contains("project-secret"))
    expectFalse(text.contains("branch=feature/tmux"))
    expectTrue(text.contains("staged=true"))
    expectFalse(text.contains("/Users/asyl/private/client/project-secret"))
    expectFalse(text.contains("/Users/asyl/private/client"))
  }

  @Test
  func copiedActionContextCarriesWorkspaceContext() throws {
    let probe = CopyContextProbe()
    let registry = try ActionRegistry.builtIns(
      shellActions: ShellActionHandlers(
        openCommandPalette: { _ in
          .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
        },
        copyActionContext: { context in
          probe.copy(context)
          return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
        }
      ))
    let context = ActionContextSnapshot(
      workspace: WorkspaceActionContext(id: "workspace-1", index: 2, name: "Feature")
    )

    _ = ActionDispatcher(registry: registry).dispatch(
      ActionRequest(id: "diagnostics.copy_action_context"),
      context: context
    )

    expectEqual(probe.copiedContext?.workspace?.id, "workspace-1")
    expectEqual(probe.copiedContext?.workspace?.index, 2)
    expectEqual(probe.copiedContext?.workspace?.name, "Feature")
  }
}

private final class OpenPaletteProbe: @unchecked Sendable {
  private(set) var didOpen = false

  func open() {
    didOpen = true
  }
}

private final class CopyContextProbe: @unchecked Sendable {
  private(set) var copiedContext: ActionContextSnapshot?

  func copy(_ context: ActionContextSnapshot) {
    copiedContext = context
  }
}
