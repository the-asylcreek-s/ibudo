import IbudoCommands
import IbudoCore
import XCTest

final class BuiltInShellActionsTests: XCTestCase {
  func testOpenCommandPaletteRunsInjectedShellHandler() throws {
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

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")))
    XCTAssertTrue(probe.didOpen)
  }

  func testCopyActionContextRunsInjectedShellHandler() throws {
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

    XCTAssertEqual(
      result, .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context")))
    XCTAssertEqual(probe.copiedContext?.focusedWindowID, "window-1")
  }

  func testCopyActionContextIsUnavailableWithoutShellHandler() throws {
    let descriptor = try XCTUnwrap(
      try ActionRegistry.builtIns().descriptor(for: "diagnostics.copy_action_context"))

    XCTAssertEqual(
      descriptor.availability(ActionRequest(id: descriptor.id), ActionContextSnapshot()),
      .unavailable(
        ActionUnavailable(
          reason: "Action context copying is not available yet.",
          diagnosticCode: "missing_action_context_copy"
        ))
    )
  }

  func testActionContextFormattingIsBounded() {
    let text = ShellActionContextFormatter.format(
      ActionContextSnapshot(focusedWindowID: "window-1"))

    XCTAssertTrue(text.contains("window: window-1"))
    XCTAssertLessThan(text.count, 4_000)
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
