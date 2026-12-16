import Foundation
import Testing

@_spi(SSHCapabilityLifecycle) @testable import IbudoCore
@testable import IbudoTerminalRuntime

@MainActor
@Suite struct SSHRemoteFilesRuntimeSwiftPMTests {
  @Test(arguments: ["stable", "session", "resource"])
  func managedFilesUsesExactOwnerResourceAndRejectsLateSession(change: String) async throws {
    let fixture = try Fixture()
    let pane = fixture.target.paneContentID
    let binding = try #require(fixture.registry.sshRemoteCWDBindings[pane])
    let resource = fixture.resource
    fixture.registry.bindManagedSSHFilesRequest { actual, session, payload in
      #expect(actual == resource && session == "session")
      let request = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
      #expect(request["path"] as? String == "/project")
      if change == "session" {
        await MainActor.run { fixture.registry.sshRemoteCapabilityGenerations[pane]?.markEnded() }
      } else if change == "resource" {
        await MainActor.run {
          let replacement = ServerSSHConnectionResource(
            owner: resource.owner,
            connectionID: "replacement", generation: resource.generation,
            terminalID: resource.terminalID, profileID: resource.profileID,
            profileRevision: resource.profileRevision)
          fixture.registry.sshRemoteCWDBindings[pane] = .init(
            processGeneration: binding.processGeneration,
            launchIdentity: binding.launchIdentity, managedResource: replacement)
        }
      }
      return RemoteCapabilityFrame(
        protocolVersion: 1, channel: .filesystem,
        requestID: .init(rawValue: "managed"), sequence: 1, messageKind: .response,
        payload: Data("{\"entries\":[]}".utf8))
    }
    if change != "stable" {
      await #expect(throws: SSHRemoteFilesError.staleContext) {
        try await fixture.registry.readRemoteFiles(target: fixture.target, request: fixture.request)
      }
    } else {
      #expect(
        try await fixture.registry.readRemoteFiles(target: fixture.target, request: fixture.request)
          == .list([]))
    }
  }

  @Test(arguments: ["stable", "session", "focus"])
  func indexReadsGoToTheOwnerResourceUnderTheSameGuards(change: String) async throws {
    let fixture = try Fixture()
    let pane = fixture.target.paneContentID
    let resource = fixture.resource
    let opened = SSHFileIndexResponse.opened(
      .init(generation: "g", cursor: 1, token: "", pages: 0, total: 0))
    fixture.registry.bindManagedSSHIndexRequest { actual, session, request in
      #expect(actual == resource && session == "session")
      #expect(request == .open(root: "/project"))
      await MainActor.run {
        if change == "session" {
          fixture.registry.sshRemoteCapabilityGenerations[pane]?.markEnded()
        } else if change == "focus" {
          fixture.registry.focusedPaneContentID = "other"
          fixture.registry.focusedPaneContentID = pane
        }
      }
      return opened
    }
    if change == "stable" {
      #expect(
        try await fixture.registry.readRemoteIndex(
          target: fixture.target, request: .open(root: "/project")) == opened)
    } else {
      await #expect(throws: SSHRemoteFilesError.staleContext) {
        try await fixture.registry.readRemoteIndex(
          target: fixture.target, request: .open(root: "/project"))
      }
    }
  }

  @Test
  func indexReadIsUnavailableWithoutABoundTransport() async throws {
    let fixture = try Fixture()
    await #expect(throws: SSHRemoteFilesError.unavailable) {
      try await fixture.registry.readRemoteIndex(
        target: fixture.target, request: .open(root: "/project"))
    }
  }

  @Test(arguments: [false, true])
  func focusABADiscardsLateSuccessAndFailure(fails: Bool) async throws {
    let fixture = try Fixture()
    let task = Task {
      try await fixture.registry.readRemoteFiles(target: fixture.target, request: fixture.request)
    }
    await fixture.gate.waitForRequest()
    fixture.registry.focusedPaneContentID = "other"
    fixture.registry.focusedPaneContentID = fixture.target.paneContentID
    await fixture.gate.finish(fails: fails)
    await #expect(throws: SSHRemoteFilesError.staleContext) { try await task.value }
  }

  @Test(arguments: ["process", "generation", "tool", "cwd", "expired", "unfocused"])
  func changedContextRejectsBeforeDispatch(change: String) async throws {
    let fixture = try Fixture()
    let registry = fixture.registry
    let pane = fixture.target.paneContentID
    switch change {
    case "process": try fixture.replaceProcess()
    case "generation":
      registry.sshRemoteCapabilityGenerations[pane] = SSHCapabilityConnectionGeneration()
    case "tool": fixture.installTool(registrationGeneration: 2)
    case "cwd": fixture.installTool(cwd: "/elsewhere")
    case "expired": fixture.installTool(receivedAt: .distantPast)
    default: registry.focusedPaneContentID = nil
    }
    await #expect(throws: SSHRemoteFilesError.staleContext) {
      try await registry.readRemoteFiles(target: fixture.target, request: fixture.request)
    }
    #expect(await fixture.gate.requests == 0)
  }

  @Test(arguments: [false, true])
  func projectionABADiscardsLateResult(fails: Bool) async throws {
    let fixture = try Fixture()
    let task = Task {
      try await fixture.registry.readRemoteFiles(target: fixture.target, request: fixture.request)
    }
    await fixture.gate.waitForRequest()
    fixture.installTool(cwd: "/elsewhere")
    fixture.installTool()
    await fixture.gate.finish(fails: fails)
    await #expect(throws: SSHRemoteFilesError.staleContext) { try await task.value }
  }

  @Test(arguments: [SSHRemoteFilesError.deadline, .protocolFailure, .helperFailure])
  func shellProjectionClearBeforeDegradePreservesTransportFailure(error: SSHRemoteFilesError)
    async throws
  {
    let fixture = try Fixture()
    try fixture.useShellRoot()
    let task = Task {
      try await fixture.registry.readRemoteFiles(target: fixture.target, request: fixture.request)
    }
    await fixture.gate.waitForRequest()
    fixture.registry.sshRemoteCWDSnapshots[fixture.target.paneContentID] = nil
    fixture.registry.sshRemoteCWDTransitionRevisions[fixture.target.paneContentID, default: 0] += 1
    await fixture.gate.finish(error: error)
    await #expect(throws: error) { try await task.value }
    #expect(
      fixture.registry.sshRemoteCapabilitySnapshots[fixture.target.paneContentID]?.state == .ready)
  }

  @Test func shellProjectionClearStillRejectsLateReadFailure() async throws {
    let fixture = try Fixture()
    try fixture.useShellRoot()
    let task = Task {
      try await fixture.registry.readRemoteFiles(target: fixture.target, request: fixture.request)
    }
    await fixture.gate.waitForRequest()
    fixture.registry.sshRemoteCWDSnapshots[fixture.target.paneContentID] = nil
    await fixture.gate.finish(error: .readFailure(.notFound))
    await #expect(throws: SSHRemoteFilesError.staleContext) { try await task.value }
  }

  @Test(arguments: ["/project", "/elsewhere"])
  func kernelFallbackRootReadsWithoutAShellReport(fallback: String) async throws {
    let fixture = try Fixture()
    fixture.useFallbackRoot(fallback)
    let capture = { try fixture.registry.captureRemotePreviewSource(target: fixture.target) }
    if fallback == "/project" {
      _ = try capture()
    } else {
      #expect(throws: SSHRemoteFilesError.staleContext) { try capture() }
    }
  }

  @Test func acceptedResponseAndStableErrorsRemainTyped() async throws {
    let fixture = try Fixture()
    let task = Task {
      try await fixture.registry.readRemoteFiles(target: fixture.target, request: fixture.request)
    }
    await fixture.gate.waitForRequest()
    await fixture.gate.finish(fails: false)
    #expect(try await task.value == .list([]))
    #expect(
      SSHRemoteFilesContextValidation.error(RemoteCapabilityFrameValidationError.deadline)
        == .deadline)
    #expect(SSHRemoteFilesContextValidation.error(CancellationError()) == .cancelled)
    #expect(
      SSHRemoteFilesContextValidation.error(RemoteCapabilityFrameValidationError.malformedFrame)
        == .protocolFailure)
  }

  @Test(arguments: [false, true])
  func toolReplacementDiscardsLateResult(fails: Bool) async throws {
    let fixture = try Fixture()
    let task = Task {
      try await fixture.registry.readRemoteFiles(target: fixture.target, request: fixture.request)
    }
    await fixture.gate.waitForRequest()
    fixture.installTool(registrationGeneration: 2)
    await fixture.gate.finish(fails: fails)
    await #expect(throws: SSHRemoteFilesError.staleContext) { try await task.value }
  }

  @Test(arguments: [false, true])
  func capturedPreviewReadsWhileSidebarRemainsFocusScoped(shell: Bool) async throws {
    let fixture = try Fixture()
    if shell { try fixture.useShellRoot() }
    let focus = PreviewFocus()
    fixture.registry.focusedPaneContentID = nil
    await #expect(throws: SSHRemoteFilesError.staleContext) {
      try await fixture.registry.readRemoteFiles(target: fixture.target, request: fixture.request)
    }
    let task = Task {
      try await fixture.registry.readCapturedRemotePreview(
        target: fixture.target, request: fixture.request,
        authorization: fixture.authorization(focus: focus))
    }
    await fixture.gate.waitForRequest()
    await fixture.gate.finish(fails: false)
    #expect(try await task.value == .list([]))
    #expect(await fixture.gate.requests == 1)
  }

  @Test(arguments: ["focus", "launch", "owner", "rootABA"])
  func capturedPreviewRejectsInvalidAuthorizationBeforeDispatch(change: String) async throws {
    let fixture = try Fixture()
    let focus = PreviewFocus()
    let authorization = fixture.authorization(
      focus: focus,
      launchIdentity: change == "launch"
        ? SSHPaneLaunchIdentity.testProfile(address: "different") : nil)
    if change == "rootABA" {
      fixture.installTool(cwd: "/elsewhere")
      fixture.installTool()
    }
    if change == "focus" { focus.revision += 1 }
    if change == "owner" { focus.pane = "different-preview" }
    await #expect(throws: SSHRemoteFilesError.staleContext) {
      try await fixture.registry.readCapturedRemotePreview(
        target: fixture.target, request: fixture.request, authorization: authorization)
    }
    #expect(await fixture.gate.requests == 0)
  }

  @Test(
    arguments: [
      "focus", "terminalFocus", "process", "launch", "connection", "helper", "root", "tool",
      "clear",
    ],
    [false, true])
  func capturedPreviewInvalidationDiscardsLateResult(change: String, fails: Bool) async throws {
    let fixture = try Fixture()
    let focus = PreviewFocus()
    let sourceIdentity = try fixture.registry.captureRemotePreviewSource(target: fixture.target)
    let task = Task {
      try await fixture.registry.readCapturedRemotePreview(
        target: fixture.target, request: fixture.request,
        authorization: fixture.authorization(focus: focus))
    }
    await fixture.gate.waitForRequest()
    let registry = fixture.registry
    let pane = fixture.target.paneContentID
    switch change {
    case "focus":
      focus.pane = "other"
      focus.revision += 1
      focus.pane = "preview"
      focus.revision += 1
    case "terminalFocus":
      registry.focusedPaneContentID = "other"
      registry.focusedPaneContentID = pane
    case "process": try fixture.replaceProcess()
    case "launch":
      let binding = try #require(registry.sshRemoteCWDBindings[pane])
      registry.sshRemoteCWDBindings[pane] = .init(
        processGeneration: binding.processGeneration,
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "different"),
        managedResource: binding.managedResource)
    case "connection":
      registry.sshRemoteCapabilityGenerations[pane] = SSHCapabilityConnectionGeneration()
    case "helper":
      registry.sshRemoteCapabilitySnapshots[pane] = .init(
        paneContentID: pane, generation: fixture.target.remoteConnectionGeneration!)
    case "clear":
      registry.clearRemoteToolSnapshot(for: pane)
      fixture.installTool()
    case "root":
      fixture.installTool(cwd: "/other")
      fixture.installTool()
    default: fixture.installTool(registrationGeneration: 2)
    }
    #expect(
      registry.isCurrentRemotePreviewSource(sourceIdentity)
        == (change == "focus" || change == "terminalFocus"))
    await fixture.gate.finish(fails: fails)
    await #expect(throws: SSHRemoteFilesError.staleContext) { try await task.value }
  }

  @Test func sourceValidationIgnoresFocusAndRejectsProjectionABAWithoutRPC() async throws {
    let fixture = try Fixture()
    let identity = try fixture.registry.captureRemotePreviewSource(target: fixture.target)
    fixture.registry.focusedPaneContentID = nil
    #expect(fixture.registry.isCurrentRemotePreviewSource(identity))
    fixture.registry.focusedPaneContentID = "other"
    #expect(fixture.registry.isCurrentRemotePreviewSource(identity))
    fixture.installTool(cwd: "/elsewhere")
    #expect(!fixture.registry.isCurrentRemotePreviewSource(identity))
    fixture.installTool()
    #expect(!fixture.registry.isCurrentRemotePreviewSource(identity))
    let freshIdentity = try fixture.registry.captureRemotePreviewSource(target: fixture.target)
    #expect(fixture.registry.isCurrentRemotePreviewSource(freshIdentity))
    #expect(await fixture.gate.requests == 0)
  }

  @Test(arguments: [false, true])
  func heartbeatPreservesCapturedSourceAndPendingRead(captured: Bool) async throws {
    let fixture = try Fixture()
    let focus = PreviewFocus()
    let authorization = fixture.authorization(focus: focus)
    let task = Task {
      if captured {
        return try await fixture.registry.readCapturedRemotePreview(
          target: fixture.target, request: fixture.request, authorization: authorization)
      }
      return try await fixture.registry.readRemoteFiles(
        target: fixture.target, request: fixture.request)
    }
    await fixture.gate.waitForRequest()
    fixture.installTool()
    #expect(fixture.registry.isCurrentRemotePreviewSource(authorization.sourceIdentity))
    await fixture.gate.finish(fails: false)
    #expect(try await task.value == .list([]))
  }

  @Test(arguments: [false, true])
  func selectedFilesReadSurvivesNativeResponderBlur(beforeDispatch: Bool) async throws {
    let fixture = try Fixture()
    let selection = PreviewFocus()
    let source = try fixture.registry.captureRemotePreviewSource(target: fixture.target)
    let request = try SSHRemoteFilesRequest(
      method: .list, root: "/project", path: "/project/child")
    if beforeDispatch {
      fixture.registry.adapterObservedFocusChanged(fixture.target.paneContentID, focused: false)
    }
    let task = Task {
      try await fixture.registry.readSelectedRemoteFiles(
        target: fixture.target, request: request,
        authorization: .init(
          sourceIdentity: source, selectionRevision: selection.revision,
          currentSelectionRevision: { selection.revision }))
    }
    await fixture.gate.waitForRequest()
    fixture.registry.adapterObservedFocusChanged(fixture.target.paneContentID, focused: false)
    #expect(fixture.registry.focusedPaneContentID == nil)
    await fixture.gate.finish(fails: false)
    #expect(try await task.value == .list([]))
  }

  @Test(arguments: [false, true], ["title", "capabilities", "editor"])
  func compatibleToolUpdatesPreservePendingReads(selected: Bool, change: String) async throws {
    let fixture = try Fixture()
    if change == "title" { fixture.useTmuxRoot() }
    let selection = PreviewFocus()
    let source = try fixture.registry.captureRemotePreviewSource(target: fixture.target)
    var publications: [RemoteToolProviderSnapshot] = []
    fixture.registry.bindRemoteToolTransitionHandler { _, snapshot in
      if let snapshot { publications.append(snapshot) }
    }
    let task = Task {
      if selected {
        return try await fixture.registry.readSelectedRemoteFiles(
          target: fixture.target, request: fixture.request,
          authorization: .init(
            sourceIdentity: source, selectionRevision: selection.revision,
            currentSelectionRevision: { selection.revision }))
      }
      return try await fixture.registry.readRemoteFiles(
        target: fixture.target, request: fixture.request)
    }
    await fixture.gate.waitForRequest()
    fixture.installTool(
      title: "Updated title", capabilities: change == "capabilities" ? ["nvim.open"] : [],
      currentFile: change == "editor" ? "/project/changed.swift" : nil,
      buffers: change == "editor" ? ["/project/changed.swift"] : [])
    #expect(publications.count == 1)
    #expect(
      publications.first == fixture.registry.remoteToolSnapshot(for: fixture.target.paneContentID))
    let publishedTool = try #require(publications.first?.registrations.first)
    switch change {
    case "title": #expect(publishedTool.tmux?.targets.first?.name == "Updated title")
    case "capabilities": #expect(publishedTool.capabilities == ["nvim.open"])
    default:
      #expect(publishedTool.currentFile == "/project/changed.swift")
      #expect(publishedTool.buffers == ["/project/changed.swift"])
    }
    #expect(fixture.registry.isCurrentRemotePreviewSource(source))
    await fixture.gate.finish(fails: false)
    #expect(try await task.value == .list([]))
  }

  @Test(
    arguments: [false, true],
    ["cwd", "lifecycle", "removal", "revival", "paneABA"])
  func resourceTransitionsRejectPendingReads(selected: Bool, change: String) async throws {
    let fixture = try Fixture()
    if change == "paneABA" { fixture.useTmuxRoot() }
    let source = try fixture.registry.captureRemotePreviewSource(target: fixture.target)
    let task = Task {
      if selected {
        return try await fixture.registry.readSelectedRemoteFiles(
          target: fixture.target, request: fixture.request,
          authorization: .init(
            sourceIdentity: source, selectionRevision: 1, currentSelectionRevision: { 1 }))
      }
      return try await fixture.registry.readRemoteFiles(
        target: fixture.target, request: fixture.request)
    }
    await fixture.gate.waitForRequest()
    switch change {
    case "cwd": fixture.installTool(cwd: "/elsewhere")
    case "lifecycle": fixture.installTool(registrationGeneration: 2)
    case "removal":
      fixture.registry.clearRemoteToolSnapshot(for: fixture.target.paneContentID)
      fixture.installTool()
    case "revival":
      let previous = try #require(
        fixture.registry.remoteToolSnapshot(for: fixture.target.paneContentID))
      // Model expiry while the read is suspended without waiting for the freshness timeout.
      fixture.registry.remoteToolSnapshots[fixture.target.paneContentID] = .init(
        address: previous.address, revision: previous.revision,
        registrations: previous.registrations, receivedAt: Date().addingTimeInterval(-16))
      fixture.installTool()
    default:
      fixture.installTool(tmuxPane: "%2")
      fixture.installTool()
    }
    await fixture.gate.finish(fails: false)
    await #expect(throws: SSHRemoteFilesError.staleContext) { try await task.value }
  }

  @Test(arguments: ["selectionABA", "owner", "rootABA", "tool", "connection"], [false, true])
  func selectedFilesRejectChangedSelectionAndSource(change: String, fails: Bool) async throws {
    let fixture = try Fixture()
    let selection = PreviewFocus()
    let source = try fixture.registry.captureRemotePreviewSource(target: fixture.target)
    let task = Task {
      try await fixture.registry.readSelectedRemoteFiles(
        target: fixture.target, request: fixture.request,
        authorization: .init(
          sourceIdentity: source, selectionRevision: selection.revision,
          currentSelectionRevision: { selection.pane == "preview" ? selection.revision : nil }))
    }
    await fixture.gate.waitForRequest()
    switch change {
    case "selectionABA": selection.revision += 2
    case "owner": selection.pane = "other"
    case "rootABA":
      fixture.installTool(cwd: "/elsewhere")
      fixture.installTool()
    case "tool": fixture.installTool(registrationGeneration: 2)
    default:
      fixture.registry.sshRemoteCapabilityGenerations[fixture.target.paneContentID] =
        SSHCapabilityConnectionGeneration()
    }
    await fixture.gate.finish(fails: fails)
    await #expect(throws: SSHRemoteFilesError.staleContext) { try await task.value }
  }

  @Test(arguments: ["cwd", "process", "connection", "profile", "focus"])
  func savedResourceReadIgnoresCWDButRejectsConnectionAndFocusChanges(change: String) async throws {
    let fixture = try Fixture()
    let focus = PreviewFocus()
    let source = try fixture.registry.captureRemoteResourceSource(
      target: fixture.target, root: "/saved")
    let request = try SSHRemoteFilesRequest(method: .stat, root: "/saved", path: "/saved/file")
    let task = Task {
      try await fixture.registry.readCapturedRemotePreview(
        target: fixture.target, request: request,
        authorization: .init(
          previewPaneContentID: "preview",
          sourceLaunchIdentity: fixture.authorization(focus: focus).sourceLaunchIdentity,
          sourceIdentity: source, focusRevision: focus.revision,
          currentFocusRevision: { _ in focus.revision }))
    }
    await fixture.gate.waitForRequest()
    let pane = fixture.target.paneContentID
    switch change {
    case "cwd": fixture.installTool(cwd: "/unrelated")
    case "process": try fixture.replaceProcess()
    case "connection": fixture.registry.sshRemoteCapabilityGenerations[pane] = .init()
    case "profile":
      let binding = try #require(fixture.registry.sshRemoteCWDBindings[pane])
      fixture.registry.sshRemoteCWDBindings[pane] = .init(
        processGeneration: binding.processGeneration,
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "other"),
        managedResource: binding.managedResource)
    default: focus.revision += 1
    }
    await fixture.gate.finish(fails: false, payload: #"{"kind":"file","size":1}"#)
    if change == "cwd" {
      guard case .stat = try await task.value else {
        Issue.record("Expected a stat response")
        return
      }
      #expect(fixture.registry.isCurrentRemotePreviewSource(source))
    } else {
      await #expect(throws: SSHRemoteFilesError.staleContext) { try await task.value }
    }
  }

  @Test func selectedFilesRejectUnselectedOwnerBeforeDispatch() async throws {
    let fixture = try Fixture()
    let source = try fixture.registry.captureRemotePreviewSource(target: fixture.target)
    await #expect(throws: SSHRemoteFilesError.staleContext) {
      try await fixture.registry.readSelectedRemoteFiles(
        target: fixture.target, request: fixture.request,
        authorization: .init(
          sourceIdentity: source, selectionRevision: 1, currentSelectionRevision: { nil }))
    }
    #expect(await fixture.gate.requests == 0)
  }

  @MainActor private final class PreviewFocus {
    var pane: PaneContentID = "preview"
    var revision: UInt64 = 1
  }

  @MainActor private final class Fixture {
    let gate = FilesGate()
    let resource = managedSSHResource(connection: "files", generation: "generation")
    let registry: TerminalRuntimeRegistry
    var target: TerminalContextTarget
    let request = try! SSHRemoteFilesRequest(method: .list, root: "/project", path: "/project")
    init() throws {
      registry = TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter())
      let gate = gate
      registry.bindManagedSSHFilesRequest { _, _, _ in try await gate.request() }
      let pane: PaneContentID = "files-pane"
      registry.sshProcessLifecycleStore.publishManaged(
        try managedSSHSnapshot("connected", resource: resource), for: pane)
      let generation = SSHCapabilityConnectionGeneration()
      registry.sshRemoteCWDBindings[pane] = .init(
        processGeneration: SSHProcessGeneration(managed: resource),
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
        managedResource: resource)
      registry.sshRemoteCapabilityGenerations[pane] = generation
      var snapshot = SSHRemoteCapabilitySnapshot(paneContentID: pane, generation: generation)
      let summary = try SSHRemoteCapabilitySessionSummary(
        protocolCategory: .version1, helperVersionCategory: .bundledCompatible,
        capabilities: [.control, .filesystemTransport])
      let events: [SSHRemoteCapabilityEvent] = [
        .evaluationStarted(paneContentID: pane, generation: generation),
        .probeStarted(paneContentID: pane, generation: generation),
        .bootstrapStarted(paneContentID: pane, generation: generation),
        .helperStartBegan(paneContentID: pane, generation: generation),
        .becameReady(
          paneContentID: pane, generation: generation, sessionID: "session", summary: summary),
      ]
      for event in events {
        snapshot = try #require(SSHRemoteCapabilityReducer.reduce(snapshot, event: event))
      }
      registry.sshRemoteCapabilitySnapshots[pane] = snapshot
      let session = RemoteToolSessionAddress(
        remoteCapabilitySessionID: "session", paneContentID: pane.rawValue,
        connectionGeneration: "tools")
      let tool = RemoteToolContextAddress(
        session: session, toolKind: .nvim, toolInstanceID: "editor", toolGeneration: 1)
      target = TerminalContextTarget(
        locality: .remote, paneContentID: pane, cwdSource: .nvimPlugin, path: "/project",
        remoteConnectionGeneration: generation, remoteCapabilitySessionID: "session",
        remoteSession: session, remoteTool: tool, registrationGeneration: 1,
        localToolInstanceID: nil)
      registry.focusedPaneContentID = pane
      installTool()
    }
    /// Publishes a snapshot of a different connection so the pane's process generation changes.
    func replaceProcess() throws {
      let replacement = managedSSHResource(connection: "replacement", generation: "generation")
      registry.sshProcessLifecycleStore.publishManaged(
        try managedSSHSnapshot("connected", resource: replacement), for: target.paneContentID)
    }

    func authorization(
      focus: PreviewFocus, launchIdentity: SSHPaneLaunchIdentity? = nil
    ) -> SSHCapturedPreviewReadAuthorization {
      .init(
        previewPaneContentID: "preview",
        sourceLaunchIdentity: launchIdentity ?? sshIdentity,
        sourceIdentity: try! registry.captureRemotePreviewSource(target: target),
        focusRevision: focus.revision,
        currentFocusRevision: { pane in focus.pane == pane ? focus.revision : nil })
    }

    private var sshIdentity: SSHPaneLaunchIdentity {
      registry.sshRemoteCWDBindings[target.paneContentID]!.launchIdentity
    }

    func useShellRoot() throws {
      let binding = try #require(registry.sshRemoteCWDBindings[target.paneContentID])
      let report = try JSONDecoder().decode(
        ServerSSHHelperSnapshot.CWD.self,
        from: Data(
          """
          {"method":"shell.cwd.report","configurationGeneration":1,"reporterInstanceID":"reporter",
          "reportSequence":0,"shell":"zsh","path":"/project"}
          """.utf8))
      registry.sshRemoteCWDSnapshots[target.paneContentID] = try #require(
        SSHRemoteCWDSnapshot(
          ownerReport: report, paneContentID: target.paneContentID,
          processGeneration: binding.processGeneration,
          capabilityConnectionGeneration: target.remoteConnectionGeneration!,
          remoteCapabilitySessionID: target.remoteCapabilitySessionID!,
          launchIdentity: binding.launchIdentity))
      registry.sshRemoteCWDTransitionRevisions[target.paneContentID] = 1
      target = .init(
        locality: .remote, paneContentID: target.paneContentID, cwdSource: .sshRemote,
        path: "/project", remoteConnectionGeneration: target.remoteConnectionGeneration,
        remoteCapabilitySessionID: target.remoteCapabilitySessionID, remoteSession: nil,
        remoteTool: nil, registrationGeneration: nil, localToolInstanceID: nil)
    }

    func useFallbackRoot(_ path: String) {
      registry.sshRemoteFallbackCWDs[target.paneContentID] = .init(
        authority: "example.com", path: path, trust: .reported)
      target = .init(
        locality: .remote, paneContentID: target.paneContentID, cwdSource: .sshRemote,
        path: "/project", remoteConnectionGeneration: target.remoteConnectionGeneration,
        remoteCapabilitySessionID: target.remoteCapabilitySessionID, remoteSession: nil,
        remoteTool: nil, registrationGeneration: nil, localToolInstanceID: nil)
    }

    func useTmuxRoot() {
      let tool = RemoteToolContextAddress(
        session: target.remoteSession!, toolKind: .tmux, toolInstanceID: "tmux",
        toolGeneration: 1)
      target = .init(
        locality: .remote, paneContentID: target.paneContentID, cwdSource: .tmuxActivePane,
        path: target.path, remoteConnectionGeneration: target.remoteConnectionGeneration,
        remoteCapabilitySessionID: target.remoteCapabilitySessionID,
        remoteSession: target.remoteSession, remoteTool: tool, registrationGeneration: 1,
        localToolInstanceID: nil)
      installTool()
    }

    func installTool(
      registrationGeneration: UInt64 = 1, cwd: String = "/project", receivedAt: Date = Date(),
      title: String = "Original title", capabilities: [String] = [],
      currentFile: String? = nil, buffers: [String] = [], tmuxPane: String = "%1"
    ) {
      let revision = (registry.remoteToolPublicationRevisions[target.paneContentID] ?? 0) + 1
      let snapshot = RemoteToolProviderSnapshot(
        address: target.remoteSession!, revision: revision,
        registrations: [
          .init(
            address: target.remoteTool!, registrationID: "registration",
            registrationGeneration: registrationGeneration, capabilityID: "cap", cwd: cwd,
            tmux: target.remoteTool?.toolKind == .tmux
              ? .init(
                serverID: "server", sessionID: "$1", windowID: "@1", paneID: tmuxPane,
                targets: [.init(kind: .pane, id: tmuxPane, name: title)])
              : nil,
            capabilities: capabilities, currentFile: currentFile, buffers: buffers)
        ], receivedAt: receivedAt)
      registry.applyRemoteToolSnapshot(
        snapshot, revision: revision, for: target.paneContentID,
        generation: target.remoteConnectionGeneration!)
    }
  }
}

private actor FilesGate {
  var requests = 0
  var continuation: CheckedContinuation<RemoteCapabilityFrame, Error>?
  func request() async throws -> RemoteCapabilityFrame {
    requests += 1
    return try await withCheckedThrowingContinuation { continuation = $0 }
  }
  func waitForRequest() async { while continuation == nil { await Task.yield() } }
  func finish(error: SSHRemoteFilesError) {
    continuation?.resume(throwing: error)
    continuation = nil
  }
  func finish(fails: Bool, payload: String = #"{"entries":[]}"#) {
    if fails {
      continuation?.resume(throwing: SSHRemoteFilesError.helperFailure)
    } else {
      continuation?.resume(
        returning: RemoteCapabilityFrame(
          protocolVersion: 1, channel: .filesystem, requestID: .init(rawValue: "files"),
          sequence: 1, messageKind: .response, payload: Data(payload.utf8)))
    }
    continuation = nil
  }
}
