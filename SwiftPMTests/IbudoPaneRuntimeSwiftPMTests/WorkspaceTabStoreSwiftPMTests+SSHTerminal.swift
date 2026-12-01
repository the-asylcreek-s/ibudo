import Foundation
import IbudoCore
import Testing

@testable import IbudoPaneRuntime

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
      launchIdentity: SSHPaneLaunchIdentity.testProfile(
        address: "build-box",
        username: "deploy",
        port: 2222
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
    guard case .profile(_, _, let capturedIntent) = pane.sshTerminalContext?.launchIdentity else {
      Issue.record("Expected a saved profile SSH launch")
      return
    }
    #expect(capturedIntent.address == "build-box")
    #expect(capturedIntent.username == "deploy")
    #expect(capturedIntent.port == 2222)
    #expect(pane.fallbackTitle == "ssh build-box")
    #expect(tab.layoutState.slotRecords.flatMap(\.contentIDs).contains(paneID))
    #expect(tab.focusState.selectedPaneContentID == paneID)
    #expect(tab.focusState.lastFocusedTerminalLikePaneContentID == paneID)
  }

  @Test func layoutInstallKeepsSSHTitleWhenIncomingTitleIsMissing() throws {
    let store = WorkspaceTabStore()
    guard
      case .created(let paneID) = store.createSSHTerminalPane(
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "build-box"))
    else {
      Issue.record("Expected SSH pane creation")
      return
    }
    var incoming = try #require(store.selectedTab)
    let paneIndex = try #require(incoming.paneContents.firstIndex { $0.id == paneID })
    #expect(store.recordSSHTerminalProgramTitle("editor", for: paneID))

    store.installRestoredTabs(
      [incoming], savedTerminalDirectories: [:], savedPaneTitles: [:],
      savedWorkspaceTabTitles: [:])
    #expect(
      store.selectedTab?.paneContents[paneIndex].sshTerminalContext?
        .titleMetadata.programTitle == "editor")

    incoming.paneContents[paneIndex].sshTerminalContext?.titleMetadata.programTitle = "explicit"
    store.installRestoredTabs(
      [incoming], savedTerminalDirectories: [:], savedPaneTitles: [:],
      savedWorkspaceTabTitles: [:])
    #expect(
      store.selectedTab?.paneContents[paneIndex].sshTerminalContext?
        .titleMetadata.programTitle == "explicit")
  }

  @Test func projectsSSHProcessStateOnlyToTheOwnedSSHPane() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    guard
      case .created(let paneID) = store.createSSHTerminalPane(
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "build-box")
      )
    else {
      Issue.record("Expected SSH pane creation")
      return
    }

    #expect(store.updateSSHTerminalProcessState(.running, for: paneID))
    #expect(
      store.selectedTab?.paneContents.first { $0.id == paneID }?
        .sshTerminalContext?.processState == .running)
    #expect(!store.updateSSHTerminalProcessState(.exited, for: "missing-pane"))
  }

  @Test func updatesAndClearsReportedRemoteCWDWithoutChangingOtherSSHState() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    guard
      case .created(let paneID) = store.createSSHTerminalPane(
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "build-box")
      )
    else {
      Issue.record("Expected SSH pane creation")
      return
    }
    let originalPane = try #require(
      store.selectedTab?.paneContents.first { $0.id == paneID })
    var initialContext = try #require(originalPane.sshTerminalContext)
    initialContext.requestedRemoteCWD = RemoteLocation(
      authority: "build-box", path: "/requested", trust: .requested)
    var paneWithRequestedCWD = originalPane
    paneWithRequestedCWD.sshTerminalContext = initialContext
    _ = store.replacePaneContent(
      paneID, with: paneWithRequestedCWD, in: store.selectedTabID)
    #expect(store.recordSSHTerminalProgramTitle("top", for: paneID))
    #expect(store.updateSSHTerminalProcessState(.running, for: paneID))
    let reported = RemoteLocation(
      authority: "build-box", path: "/srv/current", trust: .reported)

    #expect(store.updateSSHTerminalReportedRemoteCWD(reported, for: paneID))
    var context = try #require(
      store.selectedTab?.paneContents.first { $0.id == paneID }?.sshTerminalContext)
    #expect(context.reportedRemoteCWD == reported)
    #expect(context.requestedRemoteCWD?.path == "/requested")
    #expect(context.titleMetadata.programTitle == "top")
    #expect(context.processState == .running)

    #expect(store.updateSSHTerminalReportedRemoteCWD(nil, for: paneID))
    context = try #require(
      store.selectedTab?.paneContents.first { $0.id == paneID }?.sshTerminalContext)
    #expect(context.reportedRemoteCWD == nil)
    #expect(context.requestedRemoteCWD?.path == "/requested")
    #expect(context.titleMetadata.programTitle == "top")
    #expect(context.processState == .running)
    #expect(!store.updateSSHTerminalReportedRemoteCWD(nil, for: paneID))

    let resolvedAfterClear = TerminalContextResolver.resolve(
      pane: try #require(store.selectedTab?.paneContents.first { $0.id == paneID }),
      workspaceID: "workspace",
      workspaceTabID: store.selectedTabID,
      providers: TerminalContextProviderStore().snapshot(),
      now: Date(timeIntervalSince1970: 30)
    )
    #expect(resolvedAfterClear.remoteCWD == context.requestedRemoteCWD)
    #expect(resolvedAfterClear.cwdSource == .requested)
    #expect(resolvedAfterClear.ssh.status == .unavailable)
    #expect(resolvedAfterClear.ssh.unavailableReasons == [.noRemoteCWD])
  }

  @Test func reportedRemoteCWDUpdateRejectsMissingAndNonSSHPane() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    let localPaneID = try #require(store.selectedTab?.paneContents.first?.id)
    let reported = RemoteLocation(
      authority: "build-box", path: "/srv/current", trust: .reported)

    #expect(!store.updateSSHTerminalReportedRemoteCWD(reported, for: localPaneID))
    #expect(!store.updateSSHTerminalReportedRemoteCWD(reported, for: "missing-pane"))
    #expect(store.selectedTab?.paneContents.first?.terminalContext?.reportedCWD == nil)
  }
}
