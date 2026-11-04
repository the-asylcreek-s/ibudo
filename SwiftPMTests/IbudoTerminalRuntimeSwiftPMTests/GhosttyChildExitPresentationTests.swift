import Foundation
import GhosttyTerminal
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct GhosttyChildExitPresentationTests {
  @Test
  func savedSSHOptsIntoHostPresentation() throws {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath, sshSessionFactory: factory)
    let profile = try SSHProfile(
      displayName: "Saved", address: "example.com", createdAt: Date(), updatedAt: Date())
    let identity = try SSHPaneLaunchIdentity(profile: profile)
    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab", paneContentID: "ssh", paneIndex: 0,
        launchIdentity: identity, argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: []),
        generation: SSHProcessGeneration()
      ))
    let handle = try #require(adapter.handles["ssh"])
    #expect(handle.view.configuration.hostPresentedChildExitCodes == [255])
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab", paneContentID: "local", paneIndex: 1, requestedCWD: "/tmp"
      ))
    #expect(adapter.handles["local"]?.view.configuration.hostPresentedChildExitCodes == [])
  }

  @Test(arguments: [false, true])
  func presentationSurvivesEarlyLateAndDuplicateExitCallbacks(childCallbackFirst: Bool) throws {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath, sshSessionFactory: factory)
    let profile = try SSHProfile(
      displayName: "Saved", address: "example.com", createdAt: Date(), updatedAt: Date())
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in reports.append(report) }
    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab", paneContentID: "ssh", paneIndex: 0,
        launchIdentity: try SSHPaneLaunchIdentity(profile: profile),
        argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: []),
        generation: SSHProcessGeneration()
      ))
    adapter.terminalDidAttachSurface("ssh")
    let handle = try #require(adapter.handles["ssh"])
    let delegate = try #require(handle.delegate)
    let session = try #require(factory.startedSessions.first)
    let report = TerminalProcessExitReport.statusOnly(.exited(code: 255))
    if childCallbackFirst {
      delegate.terminalDidReceiveChildExit(exitCode: 255, runtimeMilliseconds: 12)
      delegate.terminalDidClose(processAlive: false)
    }
    session.simulateExit(report)
    delegate.terminalDidReceiveChildExit(exitCode: 255, runtimeMilliseconds: 12)
    delegate.terminalDidClose(processAlive: false)
    session.simulateExit(report)
    session.terminalSession.sendInput(Data("ignored\n".utf8))

    #expect(handle.sshSession == nil)
    #expect(handle.view.configuration.hostPresentedChildExitCodes == [255])
    #expect(reports.count == 1)
    #expect(reports.first?.status == .exited(code: 255))
    #expect(session.writes.isEmpty)
  }
}
