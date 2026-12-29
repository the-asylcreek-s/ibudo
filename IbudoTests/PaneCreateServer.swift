import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime
import ObjectiveC
import XCTest

@testable import IbudoAppShell
@testable import IbudoServices

/// Stands in for the server's `pane.create` and `diff.open` on a real `ServerSessionCommands`: it
/// records each command, and answers like the server does. A created preview, Diff pane or split
/// terminal is put into `store`, as the stream's batch would; a file or a diff state the tab
/// already shows is reused. It writes no layout of its own.
@MainActor
final class PaneCreateServer {
  struct Command: Equatable {
    let tabID: String
    let sourcePaneID: String
    let placement: String
    let kind: String
    let path: String
    let rootPath: String?
    let sshPaneID: String?
  }

  struct DiffCommand: Equatable {
    let tabID: String
    let sourcePaneID: String
    let context: DiffPaneContext
  }

  struct BrowserCommand: Equatable {
    let tabID: String
    let sourcePaneID: String
    let placement: String
    let kind: String
    let url: String
    let profileID: String
    var sshPaneID: String?
  }

  let commands = ServerSessionCommands()
  private(set) var received: [Command] = []
  private(set) var diffReceived: [DiffCommand] = []
  private(set) var browserReceived: [BrowserCommand] = []
  /// Refuses every command with this code.
  var refusal: String?
  /// False answers without adding the pane, as a stream that is slow to deliver it.
  var deliversPane = true
  /// Keeps each answer back until `releaseReplies()`, as a slow server.
  var holdsReplies = false
  private var held: [@MainActor () -> Void] = []
  private let store: @MainActor () -> WorkspaceStore?
  private let surface: @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  private let arrived: @MainActor () -> Void
  private let prepared: @MainActor (PaneContentRecord, WorkspaceTabID) -> Void
  private let lostFocus: @MainActor () -> Void
  private let routes = ServiceRoutes()
  private var created = 0
  /// Closing a tab asks the user first, as a tab with a running command does.
  var tabCloseAsks = false
  private(set) var closedTabs: [String] = []
  private(set) var moves: [[String: String]] = []
  /// The programs `tab.create` named.
  private(set) var tabPrograms: [String] = []
  /// What a batch that removed a tab or a pane does to the app.
  var changed: @MainActor () -> Void = {}

  /// `surface` names the tab's layout view, when the test hosts one: the stream's batch updates it
  /// along with the store. `arrived` is what the app does when a batch inserts a pane.
  init(
    store: @escaping @MainActor () -> WorkspaceStore?,
    surface: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface? = { _ in nil },
    arrived: @escaping @MainActor () -> Void = {},
    prepared: @escaping @MainActor (PaneContentRecord, WorkspaceTabID) -> Void = { _, _ in },
    lostFocus: @escaping @MainActor () -> Void = {}
  ) {
    self.store = store
    self.surface = surface
    self.arrived = arrived
    self.prepared = prepared
    self.lostFocus = lostFocus
    let connection = Connection { [weak self] frame in
      Task { @MainActor in await self?.handle(frame) }
    }
    _ = commands.attach(
      connection, routes: routes, identity: ServerIdentity(serverID: "owner", epoch: "e1"))
  }

  private final class Connection: ServerSessionConnection {
    let frames = AsyncThrowingStream<Data, Error> { _ in }
    private let onSend: @Sendable (Data) -> Void
    init(_ onSend: @escaping @Sendable (Data) -> Void) { self.onSend = onSend }
    func send(_ frame: Data) throws { onSend(frame) }
    func close() {}
  }

  private func handle(_ frame: Data) async {
    guard let object = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
      let service = object["service"] as? [String: Any], let id = service["id"] as? String,
      let payload = service["payload"] as? [String: Any],
      let commandID = payload["commandId"] as? String,
      let arguments = payload["arguments"] as? [String: Any]
    else { return }
    switch payload["operation"] as? String {
    case "diff.open":
      handleDiff(id: id, commandID: commandID, arguments: arguments)
      return
    case "ssh.connect_profile":
      await handleSSHConnect(id: id, commandID: commandID, arguments: arguments)
      return
    case "ssh.reconnect":
      await handleSSHReconnect(id: id, commandID: commandID, arguments: arguments)
      return
    case "tab.create":
      if let program = arguments["program"] as? String { tabPrograms.append(program) }
      answerTabCreate(
        sourcePaneID: arguments["sourcePaneID"] as? String ?? "",
        named: arguments["tabID"] as? String, id: id, commandID: commandID)
      return
    case "tab.close":
      answerTabClose(
        tabID: WorkspaceTabID(arguments["workspaceTabID"] as? String ?? ""),
        acknowledged: arguments["acknowledged"] as? Bool ?? false, id: id, commandID: commandID)
      return
    case "pane.move_to_tab":
      answerMoveToTab(arguments.compactMapValues { $0 as? String }, id: id, commandID: commandID)
      return
    case "workspace.create":
      answerWorkspaceCreate(name: arguments["name"] as? String ?? "", id: id, commandID: commandID)
      return
    case "workspace.delete":
      answerWorkspaceDelete(
        workspaceID: arguments["workspaceID"] as? String ?? "",
        acknowledged: arguments["acknowledged"] as? Bool ?? false, id: id, commandID: commandID)
      return
    case "pane.create": break
    default: return
    }
    let kind = arguments["kind"] as? String ?? ""
    if kind == "browser" {
      handleBrowser(id: id, commandID: commandID, arguments: arguments)
      return
    }
    let location = arguments["location"] as? [String: Any] ?? [:]
    guard kind == "terminal" || !location.isEmpty else { return }
    let command = Command(
      tabID: arguments["workspaceTabID"] as? String ?? "",
      sourcePaneID: arguments["sourcePaneID"] as? String ?? "",
      placement: arguments["placement"] as? String ?? "", kind: kind,
      path: location["path"] as? String ?? "", rootPath: location["rootPath"] as? String,
      sshPaneID: location["sshPaneID"] as? String)
    received.append(command)
    if holdsReplies {
      held.append { [weak self] in self?.answer(command, id: id, commandID: commandID, location: location) }
      return
    }
    answer(command, id: id, commandID: commandID, location: location)
  }

  /// Workspace ids whose delete asks the user first, as a workspace with a running terminal does.
  var confirmedDeletes: Set<String> = []
  /// Workspace ids the stand-in deleted.
  private(set) var deletedWorkspaces: [String] = []

  private func deliver(_ reply: [String: Any], id: String) {
    if let data = try? JSONSerialization.data(withJSONObject: ["service": reply]) {
      _ = routes.deliver(id, data)
    }
  }

  private func refused(_ code: String) -> [String: Any] {
    ["error": ["code": code, "message": "refused"]]
  }

  private func created(_ commandID: String, _ fields: [String: String]) -> [String: Any] {
    ["result": ["commandId": commandID, "sequence": received.count + 1, "created": fields]]
  }

  /// Appends an unselected tab to the source pane's workspace, as the stream's batch would.
  private func answerTabCreate(
    sourcePaneID: String, named: String?, id: String, commandID: String
  ) {
    if let refusal { return deliver(refused(refusal), id: id) }
    guard
      let workspace = store()?.workspaces.first(where: { workspace in
        workspace.tabStore.tabs.contains { $0.paneContents.contains { $0.id.rawValue == sourcePaneID } }
      }), let tabID = appendTab(to: workspace.tabStore, named: named),
      let pane = workspace.tabStore.tabs.first(where: { $0.id == tabID })?.paneContents.first
    else { return deliver(refused("source_pane_not_found"), id: id) }
    prepared(pane, tabID)
    deliver(
      created(commandID, ["tabID": tabID.rawValue, "paneID": pane.id.rawValue, "slotID": "slot"]),
      id: id)
  }

  /// The tab has the caller's id when the command names one.
  private func appendTab(to tabs: WorkspaceTabStore, named name: String?) -> WorkspaceTabID? {
    guard let name else {
      guard case .created(let tabID) = tabs.createTab(select: false) else { return nil }
      return tabID
    }
    created += 1
    let made = WorkspaceTabStore(
      initialTabID: WorkspaceTabID(name), initialPaneID: PaneContentID("named-pane-\(created)"))
    return tabs.installSessionTab(made.tabs[0], saved: SessionSavedValues())
      ? WorkspaceTabID(name) : nil
  }

  private func answerTabClose(
    tabID: WorkspaceTabID, acknowledged: Bool, id: String, commandID: String
  ) {
    if holdsReplies {
      held.append { [weak self] in
        self?.answerTabClose(
          tabID: tabID, acknowledged: acknowledged, id: id, commandID: commandID)
      }
      return
    }
    if let refusal { return deliver(refused(refusal), id: id) }
    guard let workspace = store()?.workspace(containingTabID: tabID) else {
      return deliver(refused("tab_not_found"), id: id)
    }
    if !acknowledged, tabCloseAsks { return deliver(refused("requires_confirmation"), id: id) }
    guard workspace.tabStore.removeSessionTab(tabID) else {
      return deliver(refused("last_workspace_tab"), id: id)
    }
    closedTabs.append(tabID.rawValue)
    deliver(["result": ["commandId": commandID, "sequence": received.count + 1]], id: id)
    changed()
  }

  /// Records the move and puts a new pane with the same id in the target's tab. A tab left empty
  /// goes, as on the server.
  private func answerMoveToTab(_ arguments: [String: String], id: String, commandID: String) {
    moves.append(arguments)
    if let refusal { return deliver(refused(refusal), id: id) }
    let paneID = PaneContentID(arguments["paneID"] ?? "")
    if let tabs = store()?.workspace(containingPaneContentID: paneID)?.tabStore,
      let tab = tabs.tabs.first(where: { $0.paneContents.contains { $0.id == paneID } })
    {
      if tab.paneContents.count == 1 {
        _ = tabs.removeSessionTab(tab.id)
      } else {
        _ = tabs.closePaneContent(paneID, in: tab.id)
      }
      let targetID = PaneContentID(arguments["targetPaneID"] ?? "")
      if let target = tabs.tabs.first(where: { $0.paneContents.contains { $0.id == targetID } }) {
        let restoreFocus = keepFocus(in: tabs, tabID: target.id)
        _ = tabs.createLocalTerminalPane(in: target.id, paneID: paneID)
        restoreFocus()
      }
    }
    deliver(["result": ["commandId": commandID, "sequence": received.count + 1]], id: id)
    changed()
  }

  /// Appends a workspace with one tab, without selecting it, as the stream's batch would.
  private func answerWorkspaceCreate(name: String, id: String, commandID: String) {
    if let refusal { return deliver(refused(refusal), id: id) }
    guard let store = store() else { return deliver(refused("window_not_found"), id: id) }
    let shown = store.selectedWorkspaceID
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard case .created(let workspaceID) = store.createWorkspace(name: trimmed.isEmpty ? nil : trimmed),
      let workspace = store.workspaces.first(where: { $0.id == workspaceID }),
      let tab = workspace.tabStore.tabs.first, let pane = tab.paneContents.first
    else { return deliver(refused("window_not_found"), id: id) }
    store.selectWorkspace(shown)
    prepared(pane, tab.id)
    deliver(
      created(
        commandID,
        [
          "workspaceID": workspaceID.rawValue, "tabID": tab.id.rawValue,
          "paneID": pane.id.rawValue, "slotID": "slot",
        ]), id: id)
  }

  /// Removes the workspace, as the stream's batch would. The default workspace is protected.
  private func answerWorkspaceDelete(
    workspaceID: String, acknowledged: Bool, id: String, commandID: String
  ) {
    if let refusal { return deliver(refused(refusal), id: id) }
    guard let store = store(),
      let workspace = store.workspaces.first(where: { $0.id.rawValue == workspaceID })
    else { return deliver(refused("workspace_not_found"), id: id) }
    if workspace.isDefault { return deliver(refused("protected_default_workspace"), id: id) }
    if !acknowledged, confirmedDeletes.contains(workspaceID) {
      return deliver(refused("requires_confirmation"), id: id)
    }
    let wasShown = store.selectedWorkspaceID == workspace.id
    store.removeSessionWorkspace(workspace.id)
    deletedWorkspaces.append(workspaceID)
    arrived()
    // The stream's batch moves the keyboard when the focused pane is the one removed.
    if wasShown { lostFocus() }
    deliver(["result": ["commandId": commandID, "sequence": received.count + 1]], id: id)
  }

  private func handleDiff(id: String, commandID: String, arguments: [String: Any]) {
    guard let diff = arguments["diff"],
      let data = try? JSONSerialization.data(withJSONObject: diff),
      let context = try? JSONDecoder().decode(DiffPaneContext.self, from: data)
    else { return }
    let command = DiffCommand(
      tabID: arguments["workspaceTabID"] as? String ?? "",
      sourcePaneID: arguments["sourcePaneID"] as? String ?? "", context: context)
    diffReceived.append(command)
    let answer: @MainActor () -> Void = { [weak self] in
      guard let self else { return }
      let reply: [String: Any]
      if let refusal {
        reply = ["error": ["code": refusal, "message": "refused"]]
      } else if let outcome = createDiff(command) {
        if outcome.outcome == "created" { arrived() }
        reply = [
          "result": [
            "commandId": commandID, "sequence": received.count + diffReceived.count,
            "created": ["paneID": outcome.paneID, "slotID": "slot", "outcome": outcome.outcome],
          ]
        ]
      } else {
        reply = ["error": ["code": "invalid_diff", "message": "refused"]]
      }
      if let data = try? JSONSerialization.data(withJSONObject: ["service": reply]) {
        _ = routes.deliver(id, data)
      }
    }
    if holdsReplies {
      held.append(answer)
      return
    }
    answer()
  }

  private func createDiff(_ command: DiffCommand) -> (paneID: String, outcome: String)? {
    let tabID = WorkspaceTabID(command.tabID)
    guard let owner = store()?.workspace(containingTabID: tabID),
      let tab = owner.tabStore.tabs.first(where: { $0.id == tabID })
    else { return nil }
    if let existing = tab.paneContents.first(where: {
      $0.kind == .diff && $0.diffContext?.hasSameStableIdentity(as: command.context) == true
    }) {
      return (existing.id.rawValue, "reused")
    }
    guard deliversPane else {
      created += 1
      return ("undelivered-\(created)", "created")
    }
    // A stream batch changes neither selection nor focus; only the opener does.
    let restoreFocus = keepFocus(in: owner.tabStore, tabID: tabID)
    defer { restoreFocus() }
    guard case .created(let paneID) = owner.tabStore.createOrFocusDiffPane(
      context: command.context, in: tabID)
    else { return nil }
    if !command.sourcePaneID.isEmpty,
      let sourceSlot = owner.tabStore.tabs.first(where: { $0.id == tabID })?.layoutState.slotRecords
        .first(where: { $0.contentIDs.contains(PaneContentID(command.sourcePaneID)) })
    {
      _ = owner.tabStore.movePaneContent(paneID, to: sourceSlot.id, in: tabID)
    }
    if let updatedTab = owner.tabStore.tabs.first(where: { $0.id == tabID }) {
      surface(tabID)?.installRestoredTab(updatedTab)
    }
    return (paneID.rawValue, "created")
  }

  private func handleBrowser(id: String, commandID: String, arguments: [String: Any]) {
    guard let browser = arguments["browser"] as? [String: Any] else { return }
    let command = BrowserCommand(
      tabID: arguments["workspaceTabID"] as? String ?? "",
      sourcePaneID: arguments["sourcePaneID"] as? String ?? "",
      placement: arguments["placement"] as? String ?? "",
      kind: arguments["kind"] as? String ?? "",
      url: browser["url"] as? String ?? "",
      profileID: browser["profileID"] as? String ?? "",
      sshPaneID: browser["sshPaneID"] as? String)
    browserReceived.append(command)
    let answer: @MainActor () -> Void = { [weak self] in
      guard let self else { return }
      let reply: [String: Any]
      if let refusal {
        reply = ["error": ["code": refusal, "message": "refused"]]
      } else if let paneID = createBrowser(command) {
        arrived()
        reply = [
          "result": [
            "commandId": commandID,
            "sequence": received.count + diffReceived.count + browserReceived.count,
            "created": ["paneID": paneID, "slotID": "slot", "outcome": "created"],
          ]
        ]
      } else {
        reply = ["error": ["code": "invalid_request", "message": "refused"]]
      }
      if let data = try? JSONSerialization.data(withJSONObject: ["service": reply]) {
        _ = routes.deliver(id, data)
      }
    }
    if holdsReplies {
      held.append(answer)
      return
    }
    answer()
  }

  private func createBrowser(_ command: BrowserCommand) -> String? {
    let tabID = WorkspaceTabID(command.tabID)
    guard let owner = store()?.workspace(containingTabID: tabID),
      let profileID = try? BrowserProfileID(command.profileID)
    else { return nil }
    guard deliversPane else {
      created += 1
      return "undelivered-\(created)"
    }
    // A stream batch changes neither selection nor focus; only the opener does.
    let restoreFocus = keepFocus(in: owner.tabStore, tabID: tabID)
    defer { restoreFocus() }
    let context = BrowserPaneContext(currentURL: URL(string: command.url), profileID: profileID)
    guard case .created(let paneID) = owner.tabStore.createBrowserPane(context: context, in: tabID)
    else { return nil }
    return paneID.rawValue
  }

  /// Answers the commands held back, in order.
  func releaseReplies() {
    holdsReplies = false
    let pending = held
    held = []
    pending.forEach { $0() }
  }

  private func answer(_ command: Command, id: String, commandID: String, location: [String: Any]) {
    let reply: [String: Any]
    if let refusal {
      reply = ["error": ["code": refusal, "message": "refused"]]
    } else if let outcome = command.kind == "terminal"
      ? createTerminal(command) : create(command, sourceName: location["sourceName"] as? String)
    {
      if outcome.outcome == "created" { arrived() }
      reply = [
        "result": [
          "commandId": commandID, "sequence": received.count,
          "created": ["paneID": outcome.paneID, "slotID": "slot", "outcome": outcome.outcome],
        ]
      ]
    } else {
      reply = ["error": ["code": "invalid_location", "message": "refused"]]
    }
    if let data = try? JSONSerialization.data(withJSONObject: ["service": reply]) {
      _ = routes.deliver(id, data)
    }
  }

  /// The `ssh.connect_profile` commands received, as the arguments the app sent.
  private(set) var sshConnects: [[String: String]] = []
  /// The profile an `ssh.connect_profile` command connects to.
  var sshProfile: SSHProfile?

  /// Runs after the pane is made, as the server starts the connection before it answers.
  var onSSHConnect: (@MainActor (PaneContentID) async -> ServerSSHConnectionResource?)?
  /// Runs for `ssh.reconnect` with the generation the app named; throws to refuse with its code.
  var onSSHReconnect: (@MainActor (PaneContentID, String?) async throws -> ServerSSHConnectionResource?)?
  /// The `ssh.reconnect` commands received: the pane and the generation named, nil for null.
  private(set) var sshReconnects: [(paneID: String, expectedGeneration: String?)] = []
  /// What rendering the arrived pane does: prepares its terminal.
  var onSSHPaneArrived: (@MainActor (PaneContentRecord, WorkspaceTabID) -> Void)?

  private func handleSSHConnect(id: String, commandID: String, arguments: [String: Any]) async {
    sshConnects.append(arguments.compactMapValues { "\($0)" })
    let reply: [String: Any]
    if let refusal {
      reply = ["error": ["code": refusal, "message": "refused"]]
    } else if let paneID = createSSHPane(arguments) {
      _ = await onSSHConnect?(PaneContentID(paneID))
      if let tabID = (arguments["workspaceTabID"] as? String).map({ WorkspaceTabID($0) }),
        let pane = store()?.workspace(containingTabID: tabID)?.tabStore.tabs
          .first(where: { $0.id == tabID })?.paneContents.first(where: { $0.id.rawValue == paneID })
      {
        onSSHPaneArrived?(pane, tabID)
      }
      reply = [
        "result": [
          "commandId": commandID, "sequence": sshConnects.count,
          "created": ["paneID": paneID, "slotID": "slot", "outcome": "created"],
        ]
      ]
    } else {
      reply = ["error": ["code": "invalid_request", "message": "refused"]]
    }
    if let data = try? JSONSerialization.data(withJSONObject: ["service": reply]) {
      _ = routes.deliver(id, data)
    }
  }

  private func handleSSHReconnect(id: String, commandID: String, arguments: [String: Any]) async {
    guard let rawGeneration = arguments["expectedGeneration"] else {
      return XCTFail("ssh.reconnect must say which generation it replaces, or null")
    }
    let paneID = arguments["paneID"] as? String ?? ""
    let generation = rawGeneration as? String
    sshReconnects.append((paneID, generation))
    let reply: [String: Any]
    do {
      if let refusal { throw ServerServiceError.remote(code: refusal, message: "refused") }
      _ = try await onSSHReconnect?(PaneContentID(paneID), generation)
      reply = ["result": ["commandId": commandID, "sequence": sshReconnects.count]]
    } catch ServerServiceError.remote(let code, _) {
      reply = ["error": ["code": code, "message": "refused"]]
    } catch {
      reply = ["error": ["code": "internal_error", "message": "refused"]]
    }
    if let data = try? JSONSerialization.data(withJSONObject: ["service": reply]) {
      _ = routes.deliver(id, data)
    }
  }

  private func createSSHPane(_ arguments: [String: Any]) -> String? {
    guard let profile = sshProfile, let identity = try? SSHPaneLaunchIdentity(profile: profile),
      let tabID = (arguments["workspaceTabID"] as? String).map({ WorkspaceTabID($0) }),
      let owner = store()?.workspace(containingTabID: tabID)
    else { return nil }
    guard deliversPane else { return "undelivered" }
    let restoreFocus = keepFocus(in: owner.tabStore, tabID: tabID)
    defer { restoreFocus() }
    guard case .created(let paneID) = owner.tabStore.createSSHTerminalPane(
      launchIdentity: identity, in: tabID)
    else { return nil }
    if let sourceRaw = arguments["sourcePaneID"] as? String, !sourceRaw.isEmpty,
      let sourceSlot = owner.tabStore.tabs.first(where: { $0.id == tabID })?.layoutState.slotRecords
        .first(where: { $0.contentIDs.contains(PaneContentID(sourceRaw)) })
    {
      _ = owner.tabStore.movePaneContent(paneID, to: sourceSlot.id, in: tabID)
    }
    if let updatedTab = owner.tabStore.tabs.first(where: { $0.id == tabID }) {
      surface(tabID)?.installRestoredTab(updatedTab)
    }
    return paneID.rawValue
  }

  private func createTerminal(_ command: Command) -> (paneID: String, outcome: String)? {
    let tabID = WorkspaceTabID(command.tabID)
    guard deliversPane else {
      created += 1
      return ("undelivered-\(created)", "created")
    }
    guard let owner = store()?.workspace(containingTabID: tabID) else { return nil }
    let source = PaneContentID(command.sourcePaneID)
    let axis: SerializedSplitAxis = command.placement == "splitBelow" ? .vertical : .horizontal
    guard
      let paneID = owner.tabStore.splitTestPane(
        from: source, in: tabID, axis: axis, surface: surface(tabID), prepare: prepared)
    else { return nil }
    return (paneID.rawValue, "created")
  }

  private func create(_ command: Command, sourceName: String?) -> (paneID: String, outcome: String)? {
    guard let owner = store()?.workspace(containingTabID: WorkspaceTabID(command.tabID)),
      let tab = owner.tabStore.tabs.first(where: { $0.id.rawValue == command.tabID })
    else { return nil }
    let location: FilePreviewLocation
    if let sshPaneID = command.sshPaneID {
      guard
        let launch = store()?.workspaces.flatMap(\.tabStore.tabs).flatMap(\.paneContents)
          .first(where: { $0.id.rawValue == sshPaneID })?.sshTerminalContext?.launchIdentity,
        let remote = try? RemoteFileLocation(
          sourcePaneContentID: PaneContentID(sshPaneID), launchIdentity: launch,
          rootPath: command.rootPath ?? "", path: command.path, sourceName: sourceName)
      else { return nil }
      location = .remote(remote)
    } else {
      guard let local = try? LocalFileLocation(path: command.path, rootPath: command.rootPath)
      else { return nil }
      location = .local(local)
    }
    if let existing = tab.paneContents.first(where: {
      $0.kind == .filePreview && $0.filePreviewContext?.location.matchesSameFile(location) == true
    }) {
      return (existing.id.rawValue, "reused")
    }
    if deliversPane {
      let context = FilePreviewPaneContext(location: location)
      let source = PaneContentID(command.sourcePaneID)
      // A stream batch changes neither selection nor focus; only the opener does.
      let restoreFocus = keepFocus(in: owner.tabStore, tabID: tab.id)
      defer { restoreFocus() }
      guard
        case .created(let paneID) = owner.tabStore.createOrFocusLocalFilePreviewPane(
          context: context, in: tab.id, inSplitContaining: source)
      else { return nil }
      if let updatedTab = owner.tabStore.tabs.first(where: { $0.id == tab.id }) {
        surface(tab.id)?.installRestoredTab(updatedTab)
      }
      return (paneID.rawValue, "created")
    }
    created += 1
    return ("undelivered-\(created)", "created")
  }

  /// The store's `create` calls select and focus the new pane. This returns what puts the tab's
  /// selected pane and the surface's keyboard pane back, as the stream's batch leaves them.
  private func keepFocus(in tabStore: WorkspaceTabStore, tabID: WorkspaceTabID) -> () -> Void {
    let tabSurface = surface(tabID)
    let tab = tabStore.tabs.first { $0.id == tabID }
    let selected = tab?.focusState.selectedPaneContentID
    let keyboard = tab?.paneContents.first {
      tabSurface?.isKeyboardFocusedPaneContentID($0.id) == true
    }?.id
    return {
      if let selected { _ = tabStore.selectPaneContent(selected, in: tabID) }
      if let restored = tabStore.tabs.first(where: { $0.id == tabID }) {
        tabSurface?.installRestoredTab(restored)
      }
      tabSurface?.setKeyboardFocusedPaneContentID(keyboard)
    }
  }
}

private nonisolated(unsafe) var paneCreateServerKey: UInt8 = 0

@MainActor
extension IbudoRuntime {
  /// Stands in for the server a test runtime has none of. The previews opened through the runtime
  /// are made by it.
  var paneCreateServer: PaneCreateServer {
    if let server = objc_getAssociatedObject(self, &paneCreateServerKey) as? PaneCreateServer {
      return server
    }
    let server = PaneCreateServer(
      store: { [weak self] in self?.workspaceStore },
      surface: { [weak self] in self?.bonsplitWorkspaceTabSurfaceRegistry.surface(for: $0) },
      arrived: { [weak self] in self?.scheduleFileTreeRuntimeReconcile() },
      prepared: { [weak self] pane, tab in self?.terminalRuntimeBootstrap.prepareSyncedPane(pane, in: tab) },
      lostFocus: { [weak self] in self?.focusSelectedLocalWorkspacePane() })
    sessionCommandsForTesting = server.commands
    objc_setAssociatedObject(self, &paneCreateServerKey, server, .OBJC_ASSOCIATION_RETAIN)
    return server
  }

  /// Stands in for the server's `ssh.connect_profile`: the pane it makes arrives and is prepared, as
  /// rendering does. Without an SSH service the owner's accepted connection is reported directly.
  @discardableResult
  func standInSSHServer(profile: SSHProfile) -> PaneCreateServer {
    let server = paneCreateServer
    server.sshProfile = profile
    server.onSSHPaneArrived = { [weak self] pane, tabID in
      guard let self else { return }
      if self.terminalRuntimeBootstrap.managedSSHRuntime != nil {
        self.terminalRuntimeBootstrap.prepare(pane, in: tabID)
      } else {
        try? self.terminalRuntimeRegistry.prepareManagedSSHPaneForTesting(pane, in: tabID)
      }
    }
    return server
  }

  /// Dispatches the action and returns once the preview pane is in the store.
  func dispatchPreviewOpen(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) async throws -> ActionDispatchResult {
    _ = paneCreateServer
    return try await actionDispatcher.dispatchAsync(request, context: context)
  }

  /// Dispatches `browser.open_url` through the stand-in server and returns once the pane is here.
  func dispatchBrowserOpen(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) async throws -> ActionDispatchResult {
    _ = paneCreateServer
    return try await actionDispatcher.dispatchAsync(request, context: context)
  }

  /// Dispatches a create or delete the way the palette does, and returns once the tab or
  /// workspace is in the store (or gone from it).
  @discardableResult
  func dispatchThroughServer(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) async throws -> ActionDispatchResult {
    try await dispatchPreviewOpen(request, context: context)
  }
}

/// The async create path's receipt carries the new ids, so tests that only need it to have
/// succeeded check the case.
func assertSucceeded(
  _ result: ActionDispatchResult, file: StaticString = #filePath, line: UInt = #line
) {
  guard case .succeeded = result else {
    return XCTFail("Action did not succeed: \(result)", file: file, line: line)
  }
}

/// Polls until a pane the stand-in server made has reached the store.
@MainActor
func waitForPaneArrival(
  file: StaticString = #filePath, line: UInt = #line, _ arrived: @MainActor () -> Bool
) async throws {
  for _ in 0..<300 {
    if arrived() { return }
    try await Task.sleep(for: .milliseconds(10))
  }
  XCTFail("the pane did not arrive", file: file, line: line)
}

@MainActor
extension ForwardedWorkspaceGraph {
  /// Stands in for the owner's `pane.create` on a graph whose owner fixture has no stream. The
  /// caller keeps the server alive.
  func standInPaneCreateServer() -> PaneCreateServer {
    let server = PaneCreateServer(
      store: { [weak self] in self?.workspaceStore },
      surface: { [weak self] in self?.surfaceRegistry.surface(for: $0) },
      prepared: { [weak self] pane, tab in self?.terminalBootstrap.prepareSyncedPane(pane, in: tab) })
    sessionWriter.stopObservingLayout()
    sessionWriter.sessionCommands = server.commands
    return server
  }
}

/// Waits for the selected tab to show a preview, of this file when `location` is given, and returns it.
@MainActor
func openedPreview(
  in tabs: WorkspaceTabStore, location: RemoteFileLocation? = nil, file: StaticString = #filePath,
  line: UInt = #line
) async throws -> PaneContentRecord {
  var preview: PaneContentRecord?
  try await waitForPaneArrival(file: file, line: line) {
    preview = tabs.selectedTab?.paneContents.first { pane in
      pane.kind == .filePreview
        && (location.map { pane.filePreviewContext?.location == .remote($0) } ?? true)
    }
    return preview != nil
  }
  return try XCTUnwrap(preview, file: file, line: line)
}

/// Writes the server-owned keys of a pane row into a test store, as the stream's batch does, and
/// tells the managed runtime that rows changed.
@MainActor
func writeSSHRow(
  _ paneID: String, resource: ServerSSHConnectionResource, state: SSHConnectionRowState,
  in workspaceStore: WorkspaceStore, managed: ManagedSSHConnectionRuntime?
) {
  let id = PaneContentID(paneID)
  guard let owner = workspaceStore.workspace(containingPaneContentID: id),
    let tab = owner.tabStore.tabs.first(where: { $0.paneContents.contains { $0.id == id } }),
    var pane = tab.paneContents.first(where: { $0.id == id }), pane.sshTerminalContext != nil
  else { return }
  pane.sshTerminalContext?.serverResource = resource
  pane.sshTerminalContext?.connection = state
  pane.sshTerminalContext?.processState = state.processState
  _ = owner.tabStore.replacePaneContent(id, with: pane, in: tab.id)
  managed?.rowsChanged()
}

@MainActor
extension ForwardedWorkspaceGraph {
  /// This graph's store receives the owner fixture's connection rows.
  func mirrorSSHRows(from owner: OwnerPaneService) {
    owner.rowSinks.add { [weak self] paneID, resource, state in
      guard let self else { return }
      writeSSHRow(
        paneID, resource: resource, state: state, in: workspaceStore,
        managed: terminalBootstrap.managedSSHRuntime)
    }
  }
}

@MainActor
extension IbudoRuntime {
  func mirrorSSHRows(from owner: OwnerPaneService) {
    owner.rowSinks.add { [weak self] paneID, resource, state in
      guard let self else { return }
      writeSSHRow(
        paneID, resource: resource, state: state, in: workspaceStore,
        managed: terminalRuntimeBootstrap.managedSSHRuntime)
    }
  }
}

@MainActor
extension WorkspaceTabStore {
  @discardableResult
  func splitTestPane(
    from sourcePaneID: PaneContentID,
    in tabID: WorkspaceTabID? = nil,
    axis: SerializedSplitAxis = .horizontal,
    surface: BonsplitWorkspaceTabSurface? = nil,
    prepare: (@MainActor (PaneContentRecord, WorkspaceTabID) -> Void)? = nil
  ) -> PaneContentID? {
    let targetTabID = tabID ?? selectedTabID
    guard let tab = tabs.first(where: { $0.id == targetTabID }),
      let sourceSlot = tab.layoutState.slotRecords.first(where: { $0.contentIDs.contains(sourcePaneID) })
    else { return nil }
    let previousSelections = Dictionary(
      uniqueKeysWithValues: tab.layoutState.slotRecords.map { ($0.id, $0.selectedContentID) })
    guard case .created(let newPaneID) = createLocalTerminalPane(
      inheritingFrom: sourcePaneID, in: targetTabID)
    else { return nil }
    guard let afterCreate = tabs.first(where: { $0.id == targetTabID }),
      let newPane = afterCreate.paneContents.first(where: { $0.id == newPaneID })
    else { return nil }
    let existingSlots = Set(afterCreate.layoutState.slotRecords.map(\.id))
    var slotNum = existingSlots.count + 1
    while existingSlots.contains(PaneSlotID("slot-\(slotNum)")) { slotNum += 1 }
    let newSlotID = PaneSlotID("slot-\(slotNum)")
    let now = Date()
    let branch = SerializedSplitLayoutBranch(
      id: "split-\(UUID().uuidString)", axis: axis, ratio: 0.5,
      first: .leaf(slotID: sourceSlot.id), second: .leaf(slotID: newSlotID))
    let updatedSlots: [PaneSlotRecord] = afterCreate.layoutState.slotRecords.map { slot in
      let filtered = slot.contentIDs.filter { $0 != newPaneID }
      // The server leaves every existing slot's selected tab alone.
      let selected =
        slot.selectedContentID == newPaneID
        ? previousSelections[slot.id] ?? filtered.first : slot.selectedContentID
      return PaneSlotRecord(
        id: slot.id, contentIDs: filtered, selectedContentID: selected,
        createdAt: slot.createdAt, updatedAt: now)
    } + [
      PaneSlotRecord(
        id: newSlotID, contentIDs: [newPaneID], selectedContentID: newPaneID,
        createdAt: now, updatedAt: now)
    ]
    let layout = WorkspaceTabLayoutState(
      root: Self.replacingLeaf(sourceSlot.id, in: afterCreate.layoutState.root, with: .split(branch)),
      selectedSlotID: newSlotID,
      slotRecords: updatedSlots)
    guard case .applied = applyBonsplitLayoutSnapshot(layout, to: targetTabID, now: now),
      let updatedTab = tabs.first(where: { $0.id == targetTabID })
    else { return nil }
    prepare?(newPane, targetTabID)
    surface?.installRestoredTab(updatedTab)
    return newPaneID
  }

  private static func replacingLeaf(
    _ target: PaneSlotID, in node: SerializedSplitLayoutNode,
    with replacement: SerializedSplitLayoutNode
  ) -> SerializedSplitLayoutNode {
    switch node {
    case .leaf(let slotID):
      return slotID == target ? replacement : node
    case .split(let branch):
      return .split(
        SerializedSplitLayoutBranch(
          id: branch.id, axis: branch.axis, ratio: branch.ratio,
          first: replacingLeaf(target, in: branch.first, with: replacement),
          second: replacingLeaf(target, in: branch.second, with: replacement)))
    }
  }
}
