import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct ActionContextSnapshotSwiftPMTests {
  @Test
  func paneAndTerminalLikeContextsCarryResolvedTerminalSnapshots() {
    let resolved = ResolvedTerminalContextSnapshot(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneContentID: "pane-1",
      paneKind: .terminal,
      resolvedAt: Date(timeIntervalSince1970: 42),
      localCWD: "/nvim",
      providerGeneration: 7,
      cwdSource: .nvimPlugin
    )

    let focusedPane = PaneActionContext(
      id: "pane-1",
      index: 1,
      kind: .terminal,
      title: "Terminal",
      localCWD: resolved.localCWD,
      resolvedTerminalContext: resolved
    )
    let lastTerminalLike = TerminalLikeActionContext(
      id: "pane-1",
      localCWD: resolved.localCWD,
      resolvedTerminalContext: resolved
    )

    expectEqual(focusedPane.localCWD, "/nvim")
    expectEqual(focusedPane.resolvedTerminalContext, resolved)
    expectEqual(lastTerminalLike.localCWD, "/nvim")
    expectEqual(lastTerminalLike.resolvedTerminalContext, resolved)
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
