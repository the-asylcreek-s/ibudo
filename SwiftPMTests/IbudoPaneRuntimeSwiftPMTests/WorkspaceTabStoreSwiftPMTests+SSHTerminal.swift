import Foundation
import IbudoCore
import IbudoPaneRuntime
import Testing

@MainActor
struct WorkspaceTabStoreSSHTerminalSwiftPMTests {
  @Test func createsFocusedSSHTerminalPaneRecordInSelectedTab() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/local",
      now: Date(timeIntervalSince1970: 10)
    )
    let selectedTabID = try #require(store.selectedTab?.id)

    let result = store.createSSHTerminalPane(
      hostIntent: SSHHostIntent(
        rawHost: "build-box",
        requestedUser: "deploy",
        requestedPort: 2222
      ),
      now: Date(timeIntervalSince1970: 20)
    )

    guard case .created(let paneID) = result else {
      Issue.record("Expected SSH pane creation, got \(result)")
      return
    }

    let tab = try #require(store.selectedTab)
    let pane = try #require(tab.paneContents.first { $0.id == paneID })
    #expect(tab.id == selectedTabID)
    #expect(pane.kind == .sshTerminal)
    #expect(pane.terminalContext == nil)
    guard case .manual(let capturedIntent) = pane.sshTerminalContext?.launchIdentity else {
      Issue.record("Expected a manual SSH launch")
      return
    }
    #expect(capturedIntent.rawHost == "build-box")
    #expect(capturedIntent.requestedUser == "deploy")
    #expect(capturedIntent.requestedPort == 2222)
    #expect(pane.fallbackTitle == "ssh build-box")
    #expect(tab.layoutState.slotRecords.flatMap(\.contentIDs).contains(paneID))
    #expect(tab.focusState.selectedPaneContentID == paneID)
    #expect(tab.focusState.lastFocusedTerminalLikePaneContentID == paneID)
  }

  @Test func projectsSSHProcessStateOnlyToTheOwnedSSHPane() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    guard case .created(let paneID) = store.createSSHTerminalPane(
      hostIntent: SSHHostIntent(rawHost: "build-box")
    ) else {
      Issue.record("Expected SSH pane creation")
      return
    }

    #expect(store.updateSSHTerminalProcessState(.running, for: paneID))
    #expect(store.selectedTab?.paneContents.first { $0.id == paneID }?
      .sshTerminalContext?.processState == .running)
    #expect(!store.updateSSHTerminalProcessState(.exited, for: "missing-pane"))
  }
}
