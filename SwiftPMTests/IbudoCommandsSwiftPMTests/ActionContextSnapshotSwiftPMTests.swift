import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct ActionContextSnapshotSwiftPMTests {
  @Test
  func routeContextCanCarryPaneTargetsWhileNativeInputOwnsKeyboardFocus() {
    let selectedPane = PaneActionContext(
      id: "pane-2",
      index: 2,
      kind: .filePreview,
      title: "Preview"
    )
    let deliveryTargetPane = PaneActionContext(
      id: "pane-3",
      index: 3,
      kind: .terminal,
      title: "Terminal"
    )
    let actionContext = ActionContextSnapshot(
      selectedPane: selectedPane,
      deliveryTargetPane: deliveryTargetPane,
      lastTerminalLikePane: TerminalLikeActionContext(id: "pane-3")
    )

    let routeContext = ShortcutRouteContext(
      activeContexts: [.workspace],
      nativeTextInputFocused: true,
      terminalFocused: false,
      actionContext: actionContext
    )

    #expect(routeContext.nativeTextInputFocused)
    #expect(!routeContext.terminalFocused)
    #expect(routeContext.actionContext.keyboardOwnerPane == nil)
    expectEqual(routeContext.actionContext.selectedOrCurrentPane, selectedPane)
    expectEqual(routeContext.actionContext.commandDeliveryTargetPane, deliveryTargetPane)
    expectEqual(routeContext.actionContext.lastTerminalLikePane?.id, "pane-3")
  }

  @Test
  func paneContextEqualityIgnoresVolatileResolvedSnapshotDetails() {
    let first = resolvedSnapshot(resolvedAt: Date(timeIntervalSince1970: 1))
    let second = resolvedSnapshot(resolvedAt: Date(timeIntervalSince1970: 2))

    let firstContext = PaneActionContext(
      id: "pane-1",
      index: 1,
      kind: .terminal,
      title: "Terminal",
      localCWD: "/repo",
      resolvedTerminalContext: first
    )
    let secondContext = PaneActionContext(
      id: "pane-1",
      index: 1,
      kind: .terminal,
      title: "Terminal",
      localCWD: "/repo",
      resolvedTerminalContext: second
    )

    expectEqual(firstContext, secondContext)
    expectEqual(firstContext.resolvedTerminalContext?.resolvedAt, first.resolvedAt)
    expectEqual(secondContext.resolvedTerminalContext?.resolvedAt, second.resolvedAt)
  }

  @Test
  func terminalLikeContextEqualityIgnoresVolatileResolvedSnapshotDetails() {
    let first = resolvedSnapshot(resolvedAt: Date(timeIntervalSince1970: 1))
    let second = resolvedSnapshot(resolvedAt: Date(timeIntervalSince1970: 2))

    let firstContext = TerminalLikeActionContext(
      id: "pane-1",
      localCWD: "/repo",
      resolvedTerminalContext: first
    )
    let secondContext = TerminalLikeActionContext(
      id: "pane-1",
      localCWD: "/repo",
      resolvedTerminalContext: second
    )

    expectEqual(firstContext, secondContext)
    expectEqual(firstContext.resolvedTerminalContext?.resolvedAt, first.resolvedAt)
    expectEqual(secondContext.resolvedTerminalContext?.resolvedAt, second.resolvedAt)
  }

  private func resolvedSnapshot(resolvedAt: Date) -> ResolvedTerminalContextSnapshot {
    ResolvedTerminalContextSnapshot(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneContentID: "pane-1",
      paneKind: .terminal,
      resolvedAt: resolvedAt,
      localCWD: "/repo",
      providerGeneration: 7,
      cwdSource: .nvimPlugin
    )
  }
}
