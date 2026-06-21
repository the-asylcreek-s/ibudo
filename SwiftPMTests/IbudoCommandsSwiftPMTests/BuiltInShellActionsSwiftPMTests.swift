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

    expectTrue(text.contains("window: window-1"))
    expectLessThan(text.count, 4_000)
  }

  @Test
  func actionContextFormattingIncludesWorkspaceContext() {
    let context = ActionContextSnapshot(
      workspace: WorkspaceActionContext(id: "workspace-1", index: 2, name: "Feature")
    )

    let text = ShellActionContextFormatter.format(context)

    expectTrue(text.contains("workspace:"))
    expectTrue(text.contains("workspace-1"))
    expectTrue(text.contains("2"))
    expectTrue(text.contains("Feature"))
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
