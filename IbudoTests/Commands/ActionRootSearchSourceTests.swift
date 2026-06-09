import IbudoCommands
import IbudoCore
import XCTest

final class ActionRootSearchSourceTests: XCTestCase {
  func testAvailableActionsBecomeCommandRows() throws {
    let registry = try ActionRegistry(descriptors: [
      descriptor(
        id: "diagnostics.copy_action_context",
        title: "Copy Action Context",
        availability: { _ in .available })
    ])
    let source = ActionRootSearchSource(
      registry: registry,
      shortcutLabels: ["diagnostics.copy_action_context": "cmd-shift-c"]
    )

    let rows = source.rows(context: .empty)

    XCTAssertEqual(rows.map(\.id), ["action:diagnostics.copy_action_context"])
    XCTAssertEqual(rows.first?.kind, .action)
    XCTAssertEqual(rows.first?.typeLabel, "Command")
    XCTAssertEqual(rows.first?.context, .workspace)
    XCTAssertEqual(rows.first?.shortcutLabel, "cmd-shift-c")
    XCTAssertEqual(rows.first?.primaryAction.actionID, "diagnostics.copy_action_context")
  }

  func testUnavailableAndHiddenActionsAreExcluded() throws {
    let registry = try ActionRegistry(descriptors: [
      descriptor(
        id: "pane.close",
        title: "Close Pane",
        availability: { _ in
          .unavailable(ActionUnavailable(reason: "No pane.", diagnosticCode: "missing_pane"))
        }
      ),
      descriptor(
        id: "internal.hidden",
        title: "Hidden",
        availability: { _ in
          .hidden(ActionUnavailable(reason: "Hidden.", diagnosticCode: "hidden"))
        }
      ),
    ])
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    XCTAssertTrue(source.rows(context: .empty).isEmpty)
  }

  func testOpenPaletteActionIsExcludedWhenPaletteIsOpen() throws {
    let registry = try ActionRegistry(descriptors: [
      descriptor(
        id: "command_palette.open",
        title: "Open Command Palette",
        availability: { _ in .available })
    ])
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    XCTAssertTrue(
      source.rows(
        context: RootSearchContext(
          capturedActionContext: ActionContextSnapshot(),
          activeContexts: [.commandPalette],
          paletteOpen: true
        )
      ).isEmpty)
  }

  func testActionsOutsideActiveContextsAreExcluded() throws {
    let registry = try ActionRegistry(descriptors: [
      descriptor(
        id: "terminal.clear",
        title: "Clear Terminal",
        context: .terminalPane,
        availability: { _ in .available }),
      descriptor(
        id: "diagnostics.copy_action_context",
        title: "Copy Action Context",
        context: .workspace,
        availability: { _ in .available }),
    ])
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let rows = source.rows(
      context: RootSearchContext(
        capturedActionContext: ActionContextSnapshot(),
        activeContexts: [.workspace],
        paletteOpen: false
      ))

    XCTAssertEqual(rows.map(\.id), ["action:diagnostics.copy_action_context"])
  }

  func testWorkspaceTabCreateIsTheOnlyWorkspaceTabActionWithoutPayload() throws {
    let registry = try ActionRegistry.builtIns()
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let workspaceTabRows = source.rows(context: .empty).filter {
      $0.actionID?.rawValue.hasPrefix("workspace_tab.") == true
    }

    XCTAssertEqual(workspaceTabRows.map(\.id), ["action:workspace_tab.create"])
    let firstRow = try XCTUnwrap(workspaceTabRows.first)
    XCTAssertEqual(firstRow.title, "New Tab")
    XCTAssertEqual(firstRow.subtitle, "Tab")
  }

  private func descriptor(
    id: ActionID,
    title: String,
    context: ActionContext = .workspace,
    availability: @escaping ActionAvailabilityEvaluator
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
      handler: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) }
    )
  }
}
