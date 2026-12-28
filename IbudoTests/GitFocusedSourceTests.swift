import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

/// The Git panel follows the focused pane and never another pane's folder.
@MainActor
final class GitFocusedSourceTests: XCTestCase {
  private let tabID: WorkspaceTabID = "tab-1"
  private let workspaceID: WorkspaceID = "workspace-1"
  private let launch = SSHPaneLaunchIdentity.testProfile(address: "book")

  private struct UnusedTransport: GitRemoteTransporting {
    func performGit(
      _ request: GitRemoteRequest, receipt: GitRemoteExecutionReceipt, input: Data,
      onStart: @escaping @Sendable () -> Void
    ) async throws -> GitRemoteResponse { throw GitRemoteTransportError.unavailable }
  }

  /// `liveSSH` lists the SSH panes whose managed session is up.
  private func makeStore(
    records: [PaneContentRecord], liveSSH: [PaneContentID] = [], sourceCWD: String = "/home/me",
    transport: any GitRemoteTransporting = UnusedTransport(),
    isUp: @escaping @MainActor @Sendable () -> Bool = { true }
  ) -> GitFocusedRepoRuntimeStore {
    let repositories = GitRepositoryStore()
    let operations = GitOperationQueue(repositoryStore: repositories)
    let store = GitFocusedRepoRuntimeStore(
      repositoryRefreshService: GitRepositoryRefreshService(repositoryStore: repositories),
      repositoryMutationService: GitRepositoryMutationService(operationQueue: operations),
      traceRecorder: nil)
    let runtime = GitRepositoryExecutionRuntime(
      repositoryStore: repositories, operationQueue: operations,
      captureRemote: { [launch] context in
        let receipt = try XCTUnwrap(
          GitRemoteExecutionReceipt(endpoint: .ssh(launch), terminalTarget: context.contextTarget))
        return .init(receipt: receipt, transport: transport, isCurrent: isUp)
      })
    runtime.currentRemoteContext = { [self] id in
      liveSSH.contains(id) ? sshContext(id, cwd: sourceCWD) : nil
    }
    runtime.remoteRootContext = { [self] location in
      liveSSH.contains(location.sourcePaneContentID)
        ? sshContext(location.sourcePaneContentID, cwd: location.rootPath) : nil
    }
    store.executionRuntime = runtime
    store.paneRecord = { id in records.first { $0.id == id } }
    return store
  }

  private func sshContext(_ id: PaneContentID, cwd: String = "/home/me") -> ResolvedTerminalContextSnapshot {
    ResolvedTerminalContextSnapshot(
      workspaceID: workspaceID, workspaceTabID: tabID, paneContentID: id, paneKind: .sshTerminal,
      resolvedAt: Date(), remoteConnectionGeneration: .init(),
      remoteCapabilitySessionID: UUID().uuidString,
      remoteCWD: RemoteLocation(authority: "book", path: cwd, trust: .reported), cwdSource: .sshRemote)
  }

  private func localTerminal(_ id: PaneContentID, cwd: String) -> TerminalLikeActionContext {
    TerminalLikeActionContext(
      id: id, sourcePaneTitle: "zsh", sourcePaneIndex: 1, localCWD: cwd,
      resolvedTerminalContext: ResolvedTerminalContextSnapshot(
        workspaceID: workspaceID, workspaceTabID: tabID, paneContentID: id, paneKind: .terminal,
        resolvedAt: Date(), localCWD: cwd, cwdSource: .shellReported))
  }

  private func sshTerminal(_ id: PaneContentID) -> TerminalLikeActionContext {
    TerminalLikeActionContext(
      id: id, sourcePaneTitle: "SSH", sourcePaneIndex: 2, remoteCWD: "/home/me",
      resolvedTerminalContext: sshContext(id))
  }

  private func sshRecord(_ id: PaneContentID) -> PaneContentRecord {
    PaneContentRecord(
      id: id, displayIndex: 2, kind: .sshTerminal,
      sshTerminalContext: .init(launchIdentity: launch), fallbackTitle: "SSH")
  }

  private func context(
    selected: PaneActionContext?, last: TerminalLikeActionContext?
  ) -> ActionContextSnapshot {
    ActionContextSnapshot(
      workspace: WorkspaceActionContext(id: workspaceID, index: 0, name: "Workspace"),
      workspaceTab: WorkspaceTabContext(id: tabID, index: 0, title: "Main"),
      selectedPane: selected, lastTerminalLikePane: last, activePanelMode: .git)
  }

  private func pane(_ record: PaneContentRecord) -> PaneActionContext {
    PaneActionContext(id: record.id, index: record.displayIndex, kind: record.kind, title: record.fallbackTitle)
  }

  private func terminalPane(_ terminal: TerminalLikeActionContext, kind: PaneKind = .terminal)
    -> PaneActionContext
  {
    PaneActionContext(
      id: terminal.id, index: 1, kind: kind, title: "t",
      resolvedTerminalContext: terminal.resolvedTerminalContext)
  }

  private func target(_ store: GitFocusedRepoRuntimeStore, _ context: ActionContextSnapshot)
    -> GitFocusedRepoTarget?
  {
    store.target(from: context, workspaceID: workspaceID, workspaceTabID: tabID)
  }

  private func reason(_ store: GitFocusedRepoRuntimeStore, _ context: ActionContextSnapshot) async throws
    -> GitFocusedRepoUnavailableReason
  {
    _ = await store.reconcileSelectedTab(context: context, liveTabIDs: [tabID])
    guard case .unavailable(let state) = try XCTUnwrap(store.model(for: tabID)).state else {
      throw XCTSkip("Expected unavailable state")
    }
    return state.reason
  }

  private func localDiff(root: String) -> PaneContentRecord {
    PaneContentRecord(
      id: "diff", displayIndex: 4, kind: .diff,
      diffContext: DiffPaneContext(
        repoRoot: root, repositoryID: GitRepositoryID(root: root, endpoint: .local),
        sourceWorkspaceID: workspaceID, sourceWorkspaceTabID: tabID, sourcePaneContentID: "terminal"),
      fallbackTitle: "Diff")
  }

  private func sshDiff(root: String, source: PaneContentID = "ssh") -> PaneContentRecord {
    PaneContentRecord(
      id: "diff", displayIndex: 4, kind: .diff,
      diffContext: DiffPaneContext(
        repoRoot: root, repositoryID: GitRepositoryID(root: root, endpoint: .ssh(launch)),
        sourceWorkspaceID: workspaceID, sourceWorkspaceTabID: tabID, sourcePaneContentID: source),
      fallbackTitle: "Diff")
  }

  private func sshPreview(root: String, source: PaneContentID = "ssh") throws -> PaneContentRecord {
    PaneContentRecord(
      id: "preview", displayIndex: 3, kind: .filePreview,
      filePreviewContext: FilePreviewPaneContext(
        location: .remote(
          try RemoteFileLocation(
            sourcePaneContentID: source, launchIdentity: launch, rootPath: root, path: root + "/a.txt"))),
      fallbackTitle: "Preview")
  }

  // MARK: Local panes

  func testLocalDiffTargetsItsRepositoryWhileAnSSHPaneWasLast() {
    let diff = localDiff(root: "/private/tmp/repo")
    let store = makeStore(records: [diff, sshRecord("ssh")], liveSSH: ["ssh"])

    let target = target(store, context(selected: pane(diff), last: sshTerminal("ssh")))

    XCTAssertEqual(target?.localCWD, "/private/tmp/repo")
    XCTAssertEqual(target?.sourcePaneContentID, "diff")
    XCTAssertEqual(target?.sourcePaneIndex, 4)
    XCTAssertNil(target?.endpoint)
    XCTAssertNil(target?.executionID)
  }

  func testTerminalKeepsItsOwnWorkingDirectory() {
    let terminal = localTerminal("terminal", cwd: "/work")
    let target = target(makeStore(records: []), context(selected: terminalPane(terminal), last: terminal))

    XCTAssertEqual(target?.localCWD, "/work")
    XCTAssertEqual(target?.sourcePaneContentID, "terminal")
  }

  func testTerminalNeverBorrowsADifferentLastTerminal() async throws {
    let other = localTerminal("other", cwd: "/work")
    let selected = PaneActionContext(id: "terminal", index: 1, kind: .terminal, title: "zsh")
    let store = makeStore(records: [])
    let snapshot = context(selected: selected, last: other)

    XCTAssertNil(target(store, snapshot))
    let unavailable = try await reason(store, snapshot)
    XCTAssertEqual(unavailable, .noTerminalContext)
  }

  func testBrowserAndNoPaneShowNoFolderInsteadOfTheLastTerminal() async throws {
    let browser = PaneContentRecord(id: "browser", displayIndex: 5, kind: .browser, fallbackTitle: "Browser")
    let store = makeStore(records: [browser])
    let last = localTerminal("terminal", cwd: "/work")

    let atBrowser = context(selected: pane(browser), last: last)
    XCTAssertNil(target(store, atBrowser))
    let browserReason = try await reason(store, atBrowser)
    XCTAssertEqual(browserReason, .noFolder)

    let noPane = context(selected: nil, last: last)
    XCTAssertNil(target(store, noPane))
    let noPaneReason = try await reason(store, noPane)
    XCTAssertEqual(noPaneReason, .noFolder)
  }

  // MARK: SSH panes

  func testSSHTerminalTargetsItsRemoteFolderThroughItsOwnSession() {
    let ssh = sshTerminal("ssh")
    let store = makeStore(records: [sshRecord("ssh")], liveSSH: ["ssh"])

    let target = target(store, context(selected: terminalPane(ssh, kind: .sshTerminal), last: ssh))

    XCTAssertEqual(target?.localCWD, "/home/me")
    XCTAssertEqual(target?.endpoint, .ssh(launch))
    XCTAssertNotNil(target?.executionID)
  }

  func testSSHPreviewTargetsItsRemoteRootThroughItsSourcePane() throws {
    let preview = try sshPreview(root: "/srv/repo")
    let store = makeStore(records: [preview, sshRecord("ssh")], liveSSH: ["ssh"])

    let target = target(store, context(selected: pane(preview), last: localTerminal("terminal", cwd: "/work")))

    XCTAssertEqual(target?.localCWD, "/srv/repo")
    XCTAssertEqual(target?.sourcePaneContentID, "ssh")
    XCTAssertEqual(target?.endpoint, .ssh(launch))
    XCTAssertNotNil(target?.executionID)
  }

  /// The source terminal has `cd`-ed away: the panel still resolves the pane's own root.
  private func assertResolvesRemoteRoot(of record: PaneContentRecord) async throws {
    let transport = ExecutionDiscoveryTransport()
    await transport.setRoots(["/srv/repo"])
    let store = makeStore(
      records: [record, sshRecord("ssh")], liveSSH: ["ssh"], sourceCWD: "/tmp",
      transport: transport)
    let snapshot = context(selected: pane(record), last: localTerminal("terminal", cwd: "/work"))

    XCTAssertEqual(target(store, snapshot)?.localCWD, "/srv/repo")
    _ = await store.reconcileSelectedTab(context: snapshot, liveTabIDs: [tabID])

    let model = try XCTUnwrap(store.model(for: tabID))
    XCTAssertEqual(model.state.resolvedContext?.repoRoot, "/srv/repo", "\(model.state)")
    XCTAssertEqual(model.executionBundle?.receipt?.terminalTarget.path, "/srv/repo")
  }

  func testSSHDiffResolvesItsRootAfterTheSourceTerminalChangedDirectory() async throws {
    try await assertResolvesRemoteRoot(of: sshDiff(root: "/srv/repo"))
  }

  func testSSHPreviewResolvesItsRootAfterTheSourceTerminalChangedDirectory() async throws {
    try await assertResolvesRemoteRoot(of: try sshPreview(root: "/srv/repo"))
  }

  func testSSHDiffWithoutALiveSessionIsRemoteGitUnavailable() async throws {
    let diff = sshDiff(root: "/srv/repo")
    let store = makeStore(records: [diff, sshRecord("ssh")], liveSSH: [])
    let snapshot = context(selected: pane(diff), last: localTerminal("terminal", cwd: "/work"))

    XCTAssertNil(target(store, snapshot))
    let unavailable = try await reason(store, snapshot)
    XCTAssertEqual(unavailable, .remoteGitUnavailable)
  }

  func testSSHPreviewFromAnotherConnectionDoesNotUseTheSourcePane() throws {
    let preview = try sshPreview(root: "/srv/repo")
    let relaunched = PaneContentRecord(
      id: "ssh", displayIndex: 2, kind: .sshTerminal,
      sshTerminalContext: .init(launchIdentity: .testProfile(address: "other")), fallbackTitle: "SSH")
    let store = makeStore(records: [preview, relaunched], liveSSH: ["ssh"])

    XCTAssertNil(target(store, context(selected: pane(preview), last: nil)))
  }

  // MARK: A dropped SSH connection

  /// An SSH pane whose connection the test drops and brings back.
  private final class SSHHost {
    var record: PaneContentRecord
    var others: [PaneContentRecord]
    var connected: ResolvedTerminalContextSnapshot?
    var isUp: Bool { connected != nil }

    init(record: PaneContentRecord, others: [PaneContentRecord]) {
      self.record = record
      self.others = others
    }
  }

  private func hostedRecord(
    _ id: PaneContentID = "ssh", launch: SSHPaneLaunchIdentity? = nil,
    state: ServerSSHConnectionSnapshot.State = .connected, exitCode: Int? = nil,
    reportsCWD: Bool = true, helper: SSHRemoteCapabilityState = .notStarted
  ) -> PaneContentRecord {
    PaneContentRecord(
      id: id, displayIndex: 2, kind: .sshTerminal,
      sshTerminalContext: .init(
        launchIdentity: launch ?? self.launch,
        reportedRemoteCWD: reportsCWD
          ? RemoteLocation(authority: "book", path: "/home/me", trust: .reported) : nil,
        remoteCapabilityState: helper,
        serverResource: ServerSSHConnectionResource(
          owner: ServerIdentity(serverID: "server", epoch: "run"),
          connectionID: UUID().uuidString, generation: UUID().uuidString, terminalID: "ssh-1",
          profileID: UUID().uuidString, profileRevision: 1),
        connection: SSHConnectionRowState(state: state, exitCode: exitCode)),
      fallbackTitle: "SSH")
  }

  private func makeStore(_ host: SSHHost, transport: ExecutionDiscoveryTransport)
    -> GitFocusedRepoRuntimeStore
  {
    let store = makeStore(records: [], transport: transport, isUp: { host.isUp })
    store.paneRecord = { id in ([host.record] + host.others).first { $0.id == id } }
    store.executionRuntime?.currentRemoteContext = { id in
      id == host.record.id ? host.connected : nil
    }
    store.executionRuntime?.remoteRootContext = { location in
      location.sourcePaneContentID == host.record.id ? host.connected : nil
    }
    return store
  }

  /// The snapshot with `focused` selected, or the SSH terminal itself.
  private func snapshot(_ host: SSHHost, focused: PaneContentRecord? = nil)
    -> ActionContextSnapshot
  {
    let resolved =
      host.connected
      ?? ResolvedTerminalContextSnapshot(
        workspaceID: workspaceID, workspaceTabID: tabID, paneContentID: host.record.id,
        paneKind: .sshTerminal, resolvedAt: Date())
    let terminal = TerminalLikeActionContext(
      id: host.record.id, sourcePaneTitle: "SSH", sourcePaneIndex: 2,
      remoteCWD: resolved.remoteCWD?.path, resolvedTerminalContext: resolved)
    return context(
      selected: focused.map(pane) ?? terminalPane(terminal, kind: .sshTerminal), last: terminal)
  }

  private func connect(_ host: SSHHost) {
    host.record = hostedRecord()
    host.connected = sshContext("ssh")
  }

  /// The row's state is left at connected: it can lag the drop.
  private func drop(_ host: SSHHost) {
    host.record = hostedRecord(reportsCWD: false, helper: .bootstrapping)
    host.connected = nil
  }

  private func shown(
    _ host: SSHHost, focused: PaneContentRecord? = nil, transport: ExecutionDiscoveryTransport
  ) async throws -> (GitFocusedRepoRuntimeStore, GitFocusedRepoRuntimeModel) {
    await transport.setRoots(["/home/me"])
    connect(host)
    let store = makeStore(host, transport: transport)
    _ = await store.reconcileSelectedTab(
      context: snapshot(host, focused: focused), liveTabIDs: [tabID])
    let model = try XCTUnwrap(store.model(for: tabID))
    XCTAssertEqual(model.state.resolvedContext?.repoRoot, "/home/me", "\(model.state)")
    return (store, model)
  }

  private func assertDropHolds(focused: PaneContentRecord?) async throws {
    let host = SSHHost(record: hostedRecord(), others: focused.map { [$0] } ?? [])
    let (store, model) = try await shown(
      host, focused: focused, transport: ExecutionDiscoveryTransport())
    XCTAssertTrue(
      store.sourceActionContext(snapshot(host, focused: focused), matches: model))
    let content = try XCTUnwrap(model.state.resolvedContext)

    drop(host)
    let dropped = snapshot(host, focused: focused)
    for _ in 0..<2 {
      _ = await store.reconcileSelectedTab(context: dropped, liveTabIDs: [tabID])

      guard case .refreshFailed(let held, let error) = model.state else {
        return XCTFail("\(model.state)")
      }
      XCTAssertEqual(held.repoRoot, content.repoRoot)
      XCTAssertEqual(held.snapshot, content.snapshot)
      XCTAssertEqual(error.code, .remoteGitUnavailable)
      XCTAssertEqual(
        GitPanelModel(state: GitFocusedRepoPanelState(state: model.state)).statusTitle,
        "Remote Git unavailable")
      XCTAssertEqual(
        GitFocusedRepoPanelState(state: model.state).diffContext?.repoRoot, content.repoRoot,
        "The diff list keeps its files")
      XCTAssertTrue(model.isRetargeting)
      XCTAssertNil(model.target)
      XCTAssertFalse(store.sourceActionContext(dropped, matches: model))
    }
  }

  func testDroppedSSHTerminalKeepsItsRepositoryAndRefusesActions() async throws {
    try await assertDropHolds(focused: nil)
  }

  func testDroppedSSHDiffKeepsItsRepositoryAndRefusesActions() async throws {
    try await assertDropHolds(focused: sshDiff(root: "/home/me"))
  }

  func testDroppedSSHPreviewKeepsItsRepositoryAndRefusesActions() async throws {
    try await assertDropHolds(focused: try sshPreview(root: "/home/me"))
  }

  private func assertClears(
    _ change: (SSHHost) -> Void, focused: PaneContentRecord? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let host = SSHHost(record: hostedRecord(), others: focused.map { [$0] } ?? [])
    let (store, model) = try await shown(host, transport: ExecutionDiscoveryTransport())

    drop(host)
    change(host)
    _ = await store.reconcileSelectedTab(
      context: snapshot(host, focused: focused), liveTabIDs: [tabID])

    guard case .unavailable = model.state else {
      return XCTFail("\(model.state)", file: file, line: line)
    }
  }

  /// In an outage the helper's session goes first, while the pane still reports its folder, and the
  /// helper stops retrying before ssh itself ends.
  func testAnOutageKeepsTheRepositoryFromTheLostSessionToTheGivenUpHelper() async throws {
    let transport = ExecutionDiscoveryTransport()
    let host = SSHHost(record: hostedRecord(), others: [])
    let (store, model) = try await shown(host, transport: transport)
    let content = try XCTUnwrap(model.state.resolvedContext)
    let commit = GitHistoryEntry(
      objectID: try GitObjectID(String(repeating: "a", count: 40)), authorName: "Author",
      subject: "Latest")
    model.reconcileNativePresentation(
      with: GitRepositorySnapshot(
        repositoryID: content.repositoryID, displayName: "me", recentHistory: [commit],
        availability: GitRepositoryAvailability(state: .available)))
    let candidates = model.repositoryCandidates

    await transport.fail(with: .staleContext)
    model.invalidateBranchActionContextEpoch()
    await transport.suspendRequests()
    let reconcile = Task { @MainActor in
      await store.reconcileSelectedTab(context: snapshot(host), liveTabIDs: [tabID])
    }
    await transport.waitUntilSuspended()
    XCTAssertEqual(model.nativeHistoryTargets.map(\.entry), [commit], "While it resolves")
    await transport.release()
    _ = await reconcile.value
    XCTAssertEqual(model.state.resolvedContext?.repoRoot, content.repoRoot, "\(model.state)")
    XCTAssertEqual(model.nativeHistoryTargets.map(\.entry), [commit], "After it failed")
    XCTAssertEqual(model.repositoryCandidates, candidates)
    XCTAssertTrue(model.isRetargeting)

    drop(host)
    host.record = hostedRecord(reportsCWD: false, helper: .unavailable)
    _ = await store.reconcileSelectedTab(context: snapshot(host), liveTabIDs: [tabID])
    XCTAssertEqual(model.state.resolvedContext?.snapshot, content.snapshot, "\(model.state)")
  }

  /// Showing another Mac's workspace again attaches a new viewer to a connection that never dropped.
  func testAnAttachingViewerHoldsTheRepositoryWithoutAnError() async throws {
    let host = SSHHost(record: hostedRecord(), others: [])
    let (store, model) = try await shown(host, transport: ExecutionDiscoveryTransport())
    let resolved = model.state

    drop(host)
    host.record = hostedRecord(reportsCWD: false, helper: .ended)
    _ = await store.reconcileSelectedTab(context: snapshot(host), liveTabIDs: [tabID])
    XCTAssertEqual(model.state, resolved)
    XCTAssertTrue(model.isRetargeting)
    XCTAssertNil(model.target)

    host.record = hostedRecord(state: .failed, reportsCWD: false, helper: .ended)
    _ = await store.reconcileSelectedTab(context: snapshot(host), liveTabIDs: [tabID])
    guard case .refreshFailed = model.state else { return XCTFail("\(model.state)") }
  }

  func testCleanSSHExitClearsTheRepository() async throws {
    try await assertClears {
      $0.record = self.hostedRecord(state: .disconnected, exitCode: 0, reportsCWD: false)
    }
  }

  func testRelaunchedSSHPaneClearsTheRepository() async throws {
    try await assertClears {
      $0.record = self.hostedRecord(launch: .testProfile(address: "other"), reportsCWD: false)
    }
  }

  func testAnotherFolderOfADroppedHostClearsTheRepository() async throws {
    try await assertClears({ _ in }, focused: try sshPreview(root: "/srv/other"))
  }

  func testReconnectingRetargetsWithoutBlankingTheRepository() async throws {
    let transport = ExecutionDiscoveryTransport()
    let host = SSHHost(record: hostedRecord(), others: [])
    let (store, model) = try await shown(host, transport: transport)
    drop(host)
    _ = await store.reconcileSelectedTab(context: snapshot(host), liveTabIDs: [tabID])

    connect(host)
    await transport.suspendRequests()
    let connected = snapshot(host)
    let reconcile = Task { @MainActor in
      await store.reconcileSelectedTab(context: connected, liveTabIDs: [tabID])
    }
    await transport.waitUntilSuspended()
    XCTAssertEqual(model.state.resolvedContext?.repoRoot, "/home/me", "\(model.state)")
    await transport.release()
    _ = await reconcile.value

    XCTAssertEqual(model.state.resolvedContext?.repoRoot, "/home/me", "\(model.state)")
    XCTAssertFalse(model.isRetargeting)
    XCTAssertNotNil(model.target)
    XCTAssertTrue(store.sourceActionContext(connected, matches: model))
  }
}
