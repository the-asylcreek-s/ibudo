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
    let progress = SSHStartupProgress(
      paneContentID: paneID, processGeneration: SSHProcessGeneration(),
      capabilityGeneration: SSHCapabilityConnectionGeneration(),
      startedAt: Date(timeIntervalSince1970: 10))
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
    let newer = SSHStartupProgress(
      paneContentID: paneID, processGeneration: SSHProcessGeneration(),
      capabilityGeneration: SSHCapabilityConnectionGeneration(),
      startedAt: Date(timeIntervalSince1970: 20))
    #expect(store.updateSSHStartupProgress(newer, for: paneID))
    #expect(!store.updateSSHStartupProgress(progress, for: paneID))
  }
}
