import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoServices

@MainActor
final class SSHProfileConnectorTests: XCTestCase {
  private let tab: WorkspaceTabID = "tab"
  private let source: PaneContentID = "source"
  private let profile = UUID()

  func testSendsOneCommandFromTheSelectedPaneAndFocusesTheArrivedPane() async {
    let device = ConnectDevice(tab: tab)
    device.present.insert("ssh-pane")
    let result = await device.connector().connect(
      profileID: profile, expectedRevision: 7, context: device.context(selected: source))
    XCTAssertEqual(
      result,
      .succeeded(
        ActionDispatchReceipt(
          actionID: "ssh.connect_profile", details: ["pane_id": .string("ssh-pane")])))
    XCTAssertEqual(
      device.requests,
      [ConnectDevice.Request(tab: tab, source: source, profile: profile, revision: 7)])
    XCTAssertEqual(device.steps, ["guard", "send", "refresh", "focus"])
    XCTAssertEqual(device.focused, ["ssh-pane"])
  }

  func testTheTabsFirstPaneIsTheSourceWhenNothingIsSelected() async {
    let device = ConnectDevice(tab: tab)
    device.firstPane = "first"
    device.present.insert("ssh-pane")
    _ = await device.connector().connect(
      profileID: profile, expectedRevision: nil, context: device.context(selected: nil))
    XCTAssertEqual(device.requests.map(\.source), ["first"])
    XCTAssertEqual(device.requests.map(\.revision), [nil])
  }

  func testAMacThatMovedAwayIsNotRefocused() async {
    let device = ConnectDevice(tab: tab)
    device.present.insert("ssh-pane")
    device.mayFocus = false
    let result = await device.connector().connect(
      profileID: profile, expectedRevision: nil, context: device.context(selected: source))
    guard case .succeeded = result else { return XCTFail("\(result)") }
    XCTAssertTrue(device.focused.isEmpty)
  }

  func testNoSessionStreamIsUnavailableAndSendsNothing() async {
    let device = ConnectDevice(tab: tab)
    device.hasSender = false
    let result = await device.connector().connect(
      profileID: profile, expectedRevision: nil, context: device.context(selected: source))
    XCTAssertEqual(result.unavailableCode, "session_unavailable")
    XCTAssertTrue(device.requests.isEmpty)
    XCTAssertTrue(device.focused.isEmpty)
  }

  func testARefusalIsUnavailableWithTheServersCodeAndTouchesNothing() async {
    for code in ["stale_revision", "profile_not_found", "invalid_profile", "ssh_unavailable"] {
      let device = ConnectDevice(tab: tab)
      device.reply = .failure(ServerServiceError.remote(code: code, message: "m"))
      let result = await device.connector().connect(
        profileID: profile, expectedRevision: 3, context: device.context(selected: source))
      XCTAssertEqual(result.unavailableCode, code)
      XCTAssertFalse(device.steps.contains("refresh"))
      XCTAssertTrue(device.focused.isEmpty)
    }
  }

  func testALostReplyIsAFailureNotARefusal() async {
    let device = ConnectDevice(tab: tab)
    device.reply = .failure(ServerServiceError.timeout)
    let result = await device.connector().connect(
      profileID: profile, expectedRevision: nil, context: device.context(selected: source))
    guard case .failed = result else { return XCTFail("Expected failed, got \(result)") }
    XCTAssertTrue(device.focused.isEmpty)
  }

  func testAPaneThatNeverArrivesCausesNoFocus() async {
    let device = ConnectDevice(tab: tab)
    var connector = device.connector()
    connector.paneWait = .milliseconds(80)
    let result = await connector.connect(
      profileID: profile, expectedRevision: nil, context: device.context(selected: source))
    XCTAssertEqual(result.unavailableCode, "pane_not_arrived")
    XCTAssertTrue(device.focused.isEmpty)
  }
}

extension ActionDispatchResult {
  fileprivate var unavailableCode: String? {
    guard case .unavailable(let unavailable) = self else { return nil }
    return unavailable.diagnosticCode
  }
}

/// One device's side of a connect: a store of panes and a server that answers with `reply`.
@MainActor
private final class ConnectDevice {
  struct Request: Equatable {
    let tab: WorkspaceTabID
    let source: PaneContentID
    let profile: UUID
    let revision: UInt64?
  }

  let tab: WorkspaceTabID
  var hasSender = true
  var mayFocus = true
  var firstPane: PaneContentID?
  var reply: Result<String, Error> = .success("ssh-pane")
  var present: Set<PaneContentID> = []
  let layoutChanges = LayoutChangeSignal()
  private(set) var requests: [Request] = []
  private(set) var focused: [PaneContentID] = []
  private(set) var steps: [String] = []

  init(tab: WorkspaceTabID) { self.tab = tab }

  func context(selected: PaneContentID?) -> ActionContextSnapshot {
    ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: tab, index: 0, title: "Tab"),
      selectedPane: selected.map { PaneActionContext(id: $0, index: 0, kind: .terminal, title: "T") })
  }

  func connector() -> SSHProfileConnector {
    SSHProfileConnector(
      sender: { [self] in
        guard hasSender else { return nil }
        return { [self] tab, source, profile, revision, _ in
          steps.append("send")
          requests.append(Request(tab: tab, source: source, profile: profile, revision: revision))
          return try reply.get()
        }
      },
      target: { [self] context in
        guard let source = context.selectedPane?.id ?? firstPane else { return nil }
        return (tab, source)
      },
      isPresent: { [self] pane, _ in present.contains(pane) },
      focusGuard: { [self] _ in
        steps.append("guard")
        return { [self] in mayFocus }
      },
      focus: { [self] pane, _, _ in
        steps.append("focus")
        focused.append(pane)
      },
      refreshProfiles: { [self] in steps.append("refresh") },
      layoutChanges: layoutChanges, paneWait: .seconds(5))
  }
}

/// The owner Mac: the connect reaches the server as one `ssh.connect_profile` and no pane is made here.
@MainActor
final class SSHProfileConnectOwnerTests: XCTestCase {
  func testTheOwnerSendsOneSameSlotCommandAndShowsThePaneTheServerMade() async throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in }, workspaceTabIDGenerator: .deterministic(prefix: "tab"))
    let server = runtime.standInSSHServer(profile: SSHProfileActionFixture.profile())
    let selected = try XCTUnwrap(runtime.currentActionContext().selectedPane?.id)

    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(
        id: "ssh.connect_profile",
        payload: [
          "profile_id": .string(SSHProfileActionFixture.profile().id.uuidString),
          "expected_revision": .string("4"),
        ]),
      context: runtime.currentActionContext())

    guard case .succeeded(let receipt) = result else { return XCTFail("\(result)") }
    let pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .sshTerminal })
    XCTAssertEqual(receipt.details["pane_id"], .string(pane.id.rawValue))
    XCTAssertEqual(
      runtime.currentActionContext().selectedPane?.id, pane.id, "The asking Mac focuses the pane")
    XCTAssertEqual(server.sshConnects.count, 1)
    let sent = try XCTUnwrap(server.sshConnects.first)
    XCTAssertEqual(sent["sourcePaneID"], selected.rawValue)
    XCTAssertEqual(sent["placement"], "sameSlot")
    XCTAssertEqual(sent["profileID"], SSHProfileActionFixture.profile().id.uuidString)
    XCTAssertEqual(sent["expectedRevision"], "4")
  }

  func testTheServersRefusalIsTheActionsUnavailableCode() async throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in }, workspaceTabIDGenerator: .deterministic(prefix: "tab"))
    runtime.paneCreateServer.refusal = "stale_revision"

    let result = try await runtime.actionDispatcher.dispatchAsync(
      SSHProfileActionFixture.request(), context: runtime.currentActionContext())

    guard case .unavailable(let unavailable) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(unavailable.diagnosticCode, "stale_revision")
    XCTAssertNil(runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .sshTerminal })
  }
}

/// A viewer Mac sends the same command through its session and shows the pane the server made.
extension ForwardedPaneOwnershipTests {
  func testViewerConnectSendsOneSameSlotCommandAndShowsThePaneTheServerMade() async throws {
    let owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows(), listsProfiles: true)
    let graph = try makeGraph(try await load(owner))
    defer { graph.retire() }
    graph.isDisplayed = true
    _ = graph.selectedSurface()
    let server = graph.standInSSHServer(owner)

    XCTAssertSuccess(
      try await graph.dispatchAsync(
        ActionRequest(
          id: "ssh.connect_profile",
          payload: ["profile_id": .string(OwnerPaneService.profileID.uuidString)])))

    let sent = try XCTUnwrap(server.sshConnects.first)
    XCTAssertEqual(server.sshConnects.count, 1)
    XCTAssertEqual(sent["placement"], "sameSlot")
    XCTAssertEqual(sent["profileID"], OwnerPaneService.profileID.uuidString)
    let pane = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first { $0.kind == .sshTerminal })
    XCTAssertEqual(graph.workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID, pane.id)
    let connected = await owner.connected
    XCTAssertEqual(connected, 1)
  }
}

/// The Git panel's branch picker dispatches through `dispatchCapturedGitPanelAction`, where the
/// action's sync handler would refuse it.
@MainActor
final class SSHProfileConnectFromGitPanelTests: ForwardedGitWorkspaceTestCase {
  private let request = ActionRequest(
    id: "ssh.connect_profile",
    payload: [
      "profile_id": .string(SSHProfileActionFixture.profile().id.uuidString),
      "cwd": .string("/work/app feature"),
    ])

  func testTheOwnerSendsOneConnectWithTheFolder() async throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in }, workspaceTabIDGenerator: .deterministic(prefix: "tab"))
    let server = runtime.standInSSHServer(profile: SSHProfileActionFixture.profile())

    try await assertOneConnect(
      from: runtime.currentActionContext(), runtime: runtime, server: server)
  }

  func testAViewerSendsOneConnectWithTheFolderToTheOwner() async throws {
    let fixture = try await makeLocalGitFixture(
      githubMethods: CommandRoutingLaunchBootstrap.forwardedPaneMethods(for: "ssh.connect_profile"))
    let graph = try fixture.activateRemote()
    let server = graph.standInPaneCreateServer()
    server.sshProfile = SSHProfileActionFixture.profile()

    try await assertOneConnect(
      from: graph.actionContext(), runtime: fixture.runtime, server: server)
  }

  private func assertOneConnect(
    from context: ActionContextSnapshot, runtime: IbudoRuntime, server: PaneCreateServer
  ) async throws {
    var outcome: ActionDispatchResult?
    dispatchCapturedGitPanelAction(
      request, context: context, runtime: runtime, tracing: ActionDispatchTraceContext(),
      completion: { outcome = $0 })
    try await eventually { outcome != nil }

    XCTAssertEqual(server.sshConnects.map { $0["cwd"] }, ["/work/app feature"])
  }
}
