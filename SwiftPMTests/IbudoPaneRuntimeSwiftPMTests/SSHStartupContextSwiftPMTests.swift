import Foundation
import IbudoCore
import IbudoPaneRuntime
import Testing

@MainActor
@Suite("SSHStartupContextSwiftPMTests")
struct SSHStartupContextSwiftPMTests {
  @Test func projectionIsTransientAndTitleOrRequestedCWDDoNotMakeItReady() throws {
    let store = WorkspaceTabStore()
    let identity = try SSHPaneLaunchIdentity(
      profile: SSHProfile(
        displayName: "Example", address: "example.com", createdAt: Date(), updatedAt: Date()))
    guard case .created(let paneID) = store.createSSHTerminalPane(launchIdentity: identity) else {
      Issue.record("Profile pane was not created")
      return
    }
    let resource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: "connection",
      generation: "generation", terminalID: "terminal", profileID: "profile", profileRevision: 1)
    var pane = try #require(store.selectedTab?.paneContents.first { $0.id == paneID })
    pane.sshTerminalContext?.serverResource = resource
    _ = store.replacePaneContent(paneID, with: pane, in: store.selectedTabID)
    let progress = SSHStartupProgress(
      paneContentID: paneID, managed: try Self.snapshot("accepted", resource: resource))
    #expect(store.updateSSHStartupProgress(progress, for: paneID))
    #expect(store.recordSSHTerminalProgramTitle("/title-cwd", for: paneID))
    #expect(
      store.updateSSHTerminalReportedRemoteCWD(
        RemoteLocation(authority: "example.com", path: "/requested", trust: .requested), for: paneID
      ))
    var context = try #require(
      store.selectedTab?.paneContents.first { $0.id == paneID }?.sshTerminalContext)
    context.requestedRemoteCWD = RemoteLocation(
      authority: "example.com", path: "/requested", trust: .requested)
    #expect(context.startupProgress?.phase == .running(.connecting))
    let encoded = try JSONEncoder().encode(context)
    #expect(!String(decoding: encoded, as: UTF8.self).contains("startupProgress"))
    #expect(
      try JSONDecoder().decode(SSHTerminalPaneContext.self, from: encoded).startupProgress == nil)
  }

  private static func snapshot(
    _ state: String, resource: ServerSSHConnectionResource
  ) throws -> ServerSSHConnectionSnapshot {
    try JSONDecoder().decode(
      ServerSSHConnectionSnapshot.self,
      from: Data(
        """
        {"resource":{"owner":{"serverID":"\(resource.owner.serverID)","epoch":"\(resource.owner.epoch)"},
        "connectionID":"\(resource.connectionID)","generation":"\(resource.generation)",
        "terminalID":"\(resource.terminalID)","profileID":"\(resource.profileID)",
        "profileRevision":\(resource.profileRevision)},
        "state":"\(state)","closed":false}
        """.utf8))
  }
}
