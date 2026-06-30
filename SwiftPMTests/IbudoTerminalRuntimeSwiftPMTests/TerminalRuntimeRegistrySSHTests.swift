import AppKit
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct TerminalRuntimeRegistrySSHTests {
  @Test func prepareSSHTerminalIsIdempotentAndRecordsSSHTrace() {
    let adapter = RecordingSSHTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let request = sshLaunchRequest()

    let first = registry.prepareSSHTerminal(request)
    let second = registry.prepareSSHTerminal(request)

    #expect(first.handleID == request.paneContentID)
    #expect(first.state == .running)
    #expect(second == first)
    #expect(adapter.sshPrepareRequests == [request])

    let snapshot = registry.debugSnapshot(for: request.paneContentID)
    #expect(snapshot?.state == .running)
    #expect(snapshot?.requestedCWD == nil)
    #expect(snapshot?.reportedCWD == nil)
    #expect(snapshot?.effectiveCWD == nil)

    #expect(events.map(\.name) == [
      "ssh.lifecycle.prepare",
      "ssh.lifecycle.started",
    ])
    #expect(events.allSatisfy { $0.metadataAttributes["pane_kind"] == "sshTerminal" })
    #expect(events.allSatisfy { $0.requestedCWD == nil })
  }

  @Test func prepareSSHTerminalFailureUsesSSHTraceAndNoLocalCWD() {
    let adapter = RecordingSSHTerminalRuntimeAdapter()
    let request = sshLaunchRequest(paneContentID: "ssh-failed")
    adapter.sshPrepareResults[request.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID)
    )
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }

    let result = registry.prepareSSHTerminal(request)

    #expect(result.handleID == request.paneContentID)
    #expect(result.state == .failed)
    #expect(result.failureCode == .terminalRuntimeUnavailable)
    #expect(adapter.sshPrepareRequests == [request])
    #expect(registry.debugSnapshot(for: request.paneContentID)?.requestedCWD == nil)
    #expect(events.map(\.name) == [
      "ssh.lifecycle.prepare",
      "ssh.lifecycle.failed",
    ])
  }

  @Test func headlessAdapterRecordsSSHTerminalLaunchRequests() {
    let adapter = HeadlessTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = sshLaunchRequest(paneContentID: "ssh-headless")

    let result = registry.prepareSSHTerminal(request)

    #expect(result.state == .pendingSurface)
    #expect(adapter.sshPrepareRequests == [request])
  }

  @Test func pendingSurfaceSSHRecordsStartedWhenAdapterReportsRunning() {
    let adapter = RecordingLifecycleSSHTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let request = sshLaunchRequest(paneContentID: "ssh-lifecycle")

    let result = registry.prepareSSHTerminal(request)

    #expect(result.state == .pendingSurface)
    #expect(events.map(\.name) == [
      "ssh.lifecycle.prepare",
      "terminal.lifecycle.surface_pending",
    ])

    adapter.reportLifecycle(request.paneContentID, state: .running)

    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .running)
    #expect(events.map(\.name) == [
      "ssh.lifecycle.prepare",
      "terminal.lifecycle.surface_pending",
      "ssh.lifecycle.started",
    ])
    #expect(events.last?.metadataAttributes["pane_kind"] == "sshTerminal")
  }

  @Test func pendingSurfaceSSHRecordsFailedWhenAttachStartFails() {
    let adapter = RecordingLifecycleSSHTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let request = sshLaunchRequest(paneContentID: "ssh-attach-failed")

    let result = registry.prepareSSHTerminal(request)
    #expect(result.state == .pendingSurface)

    adapter.reportLifecycle(
      request.paneContentID,
      state: .failed,
      failureCode: .terminalRuntimeUnavailable
    )

    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .failed)
    #expect(events.map(\.name) == [
      "ssh.lifecycle.prepare",
      "terminal.lifecycle.surface_pending",
      "ssh.lifecycle.failed",
    ])
    #expect(events.last?.metadataAttributes["pane_kind"] == "sshTerminal")
    #expect(events.last?.failureCode == .terminalRuntimeUnavailable)
  }

  @Test func missingSSHExecutableRecordsFailedAtAttachThroughRealFactory() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let request = SSHTerminalLaunchRequest(
      workspaceTabID: "workspace",
      paneContentID: "ssh-real-factory-missing-executable",
      paneIndex: 0,
      hostIntent: SSHHostIntent(rawHost: "example.com"),
      argv: SSHInvocation(
        executable: "/definitely/missing/ibudo-ssh-test",
        arguments: ["example.com"]
      )
    )

    let result = registry.prepareSSHTerminal(request)
    adapter.terminalDidAttachSurface(request.paneContentID)

    #expect(result.state == .pendingSurface)
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .failed)
    #expect(events.map(\.name) == [
      "ssh.lifecycle.prepare",
      "terminal.lifecycle.surface_pending",
      "ssh.lifecycle.failed",
    ])
    #expect(events.last?.failureCode == .terminalRuntimeUnavailable)
  }
}

private func sshLaunchRequest(
  paneContentID: PaneContentID = "ssh-pane"
) -> SSHTerminalLaunchRequest {
  SSHTerminalLaunchRequest(
    workspaceTabID: "workspace",
    paneContentID: paneContentID,
    paneIndex: 0,
    hostIntent: SSHHostIntent(rawHost: "example.com"),
    argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.com"])
  )
}

@MainActor
private final class RecordingSSHTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  SSHTerminalRuntimeAdapter
{
  var sshPrepareRequests: [SSHTerminalLaunchRequest] = []
  var sshPrepareResults: [PaneContentID: TerminalAdapterPrepareResult] = [:]
  private var hosts: [PaneContentID: NSView] = [:]

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .failed(.init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID))
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    sshPrepareRequests.append(request)
    return sshPrepareResults[request.paneContentID] ?? .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let host = hosts[paneContentID] {
      return host
    }
    let host = NSView()
    hosts[paneContentID] = host
    return host
  }

  func focus(_ paneContentID: PaneContentID) {}

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {}

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    nil
  }
}

@MainActor
private final class RecordingLifecycleSSHTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  SSHTerminalRuntimeAdapter,
  TerminalLifecycleReportingAdapter
{
  var lifecycleHandler:
    (@MainActor (PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?) -> Void)?

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .failed(.init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID))
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .prepared(request.paneContentID, state: .pendingSurface)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    NSView()
  }

  func focus(_ paneContentID: PaneContentID) {}

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {}

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    nil
  }

  func reportLifecycle(
    _ paneContentID: PaneContentID,
    state: TerminalRuntimeState,
    failureCode: TerminalRuntimeFailureCode? = nil
  ) {
    lifecycleHandler?(paneContentID, state, failureCode)
  }
}
