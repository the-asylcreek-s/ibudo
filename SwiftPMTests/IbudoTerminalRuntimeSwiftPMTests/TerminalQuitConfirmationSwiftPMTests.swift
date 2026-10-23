import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct TerminalQuitConfirmationTests {
  @Test func quitChecksUnfocusedTerminalsAcrossTabsWithoutClosingThem() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    #expect(!registry.needsConfirmQuit)
    for (tabID, paneID): (WorkspaceTabID, PaneContentID) in [
      ("tab-1", "idle"), ("tab-2", "busy")
    ] {
      _ = registry.prepareLocalTerminal(LocalTerminalLaunchRequest(
        workspaceTabID: tabID, paneContentID: paneID, paneIndex: 0, requestedCWD: "/tmp"))
    }
    registry.focus("idle")
    #expect(!registry.needsConfirmQuit)
    adapter.closeResults["busy"] = .requiresConfirmation(prompt)

    #expect(registry.needsConfirmQuit)
    #expect(registry.needsConfirmQuit)
    #expect(registry.pendingUserCloseConfirmationID(for: "busy") == nil)
    #expect(registry.debugSnapshot(for: "busy")?.state == .running)
    #expect(registry.focusedPaneID == "idle")
    #expect(adapter.closeCallCount == 0)
    #expect(adapter.destroyedPaneContentIDs.isEmpty)
  }

  @Test func quitQueryPreservesPendingPaneCloseConfirmation() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    _ = registry.prepareLocalTerminal(request)
    adapter.closeResults["busy"] = .requiresConfirmation(prompt)
    #expect(registry.preflightUserClose("busy", reason: .userRequested) == .requiresConfirmation(prompt))

    #expect(registry.needsConfirmQuit)
    #expect(registry.pendingUserCloseConfirmationID(for: "busy") == prompt.id)
    #expect(!registry.commitUserClose("busy"))
    #expect(adapter.closeCallCount == 0)
  }

  @Test func quitIgnoresRetiredAndFailedTerminals() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    _ = registry.prepareLocalTerminal(request)
    adapter.closeResults["busy"] = .requiresConfirmation(prompt)
    adapter.emitLifecycle("busy", state: .failed, failureCode: .terminalRuntimeUnavailable)
    #expect(!registry.needsConfirmQuit)
    registry.destroy("busy")
    #expect(!registry.needsConfirmQuit)
    #expect(adapter.preflightRequests.isEmpty)
  }

  @Test func quitConfirmsWhenLiveTerminalCannotBeChecked() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    _ = registry.prepareLocalTerminal(request)
    adapter.closeResults["busy"] = .failed(
      TerminalRuntimeFailure(code: .terminalRuntimeUnavailable, paneContentID: "busy"))
    #expect(registry.needsConfirmQuit)
    #expect(registry.debugSnapshot(for: "busy")?.state == .running)
    #expect(adapter.closeCallCount == 0)
  }

  private var request: LocalTerminalLaunchRequest {
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1", paneContentID: "busy", paneIndex: 0, requestedCWD: "/tmp")
  }

  private var prompt: ActionConfirmationPrompt {
    ActionConfirmationPrompt(
      id: "terminal-close-busy", title: "Close Terminal?", message: "Still running", destructive: true)
  }
}
