import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class WorkspaceSwitcherSectionsTests: XCTestCase {
  func testSectionsKeepServerOrderAndNumberTheirOwnWorkspaces() {
    let model = model(remotes: [
      section("mini", workspaces: ["base", "api"]),
      section("book", workspaces: ["base", "docs"]),
    ])

    XCTAssertEqual(model.sections.map(\.name), ["This Mac", "mini", "book"])
    XCTAssertEqual(model.items.map(\.name), ["base", "scratch", "base", "api", "base", "docs"])
    XCTAssertEqual(model.items.map(\.index), [1, 2, 1, 2, 1, 2])
  }

  func testSameWorkspaceIDsKeepTheirSelectionAndMutationTargets() throws {
    let mini = section("mini", workspaces: ["base", "scratch"])
    let model = model(remotes: [mini])
    let baseRows = model.items.filter { $0.id.resourceID == "base" }
    XCTAssertEqual(Set(baseRows.map(\.id)).count, 2)
    XCTAssertEqual(baseRows.map(\.isSelected), [true, false])

    let remoteScratch = reference("mini", "scratch")
    let localScratch = reference("local", "scratch")
    let prompt = ActionConfirmationPrompt(
      id: "same-prompt", title: "Delete?", message: "Terminal running", destructive: true
    )
    let actions: [WorkspaceSwitcherAction] = [
      .select(reference("mini", "base")), .rename(remoteScratch, name: "Work"),
      .delete(remoteScratch),
    ]
    var remoteActions: [WorkspaceSwitcherAction] = []
    var confirmations: [ActionDispatchConfirmation] = []
    var state = WorkspaceSwitcherViewState()
    let dispatchRemote:
      (WorkspaceSwitcherAction, ActionDispatchConfirmation) -> ActionDispatchResult = {
        action, confirmation in
        remoteActions.append(action)
        confirmations.append(confirmation)
        return .requiresConfirmation(prompt)
      }
    for action in actions {
      let result = model.perform(action, dispatchRemote: dispatchRemote) { _, _ in
        XCTFail("Remote action reached the local dispatcher")
        return .requiresConfirmation(prompt)
      }
      if case .delete = action {
        state.finishDelete(workspace: remoteScratch, result: result)
      }
    }

    let pending = try XCTUnwrap(state.confirmation)
    state.finishDelete(workspace: localScratch, result: .requiresConfirmation(prompt))
    XCTAssertNotEqual(pending.id, state.confirmation?.id)
    _ = model.perform(
      .delete(pending.workspace), confirmation: .confirmed(pending.prompt.id),
      dispatchRemote: dispatchRemote
    ) { _, _ in
      XCTFail("Remote confirmation reached the local dispatcher")
      return .requiresConfirmation(prompt)
    }
    XCTAssertEqual(remoteActions, actions + [.delete(remoteScratch)])
    XCTAssertEqual(confirmations, [.none, .none, .none, .confirmed(prompt.id)])

    guard
      case .unavailable = model.perform(
        .select(reference("mini", "base")),
        dispatchLocal: {
          _, _ in
          XCTFail("Missing remote handler fell back to the local dispatcher")
          return .requiresConfirmation(prompt)
        })
    else { return XCTFail("Expected the unhandled remote action to be unavailable") }
  }

  func testUnavailableServersKeepTheirRowsButCannotCreateRenameOrDelete() {
    let selected = WorkspaceSwitcherItem(
      id: reference("mini", "api"), index: 2, name: "api", isSelected: true, isDefault: false
    )
    let model = model(
      remotes: [
        section("mini", status: .offline, workspaces: ["base", "api"]),
        section("book", status: .unavailable(reason: "Update ibùdó on book"), workspaces: ["base"]),
        section("studio", status: .connecting, workspaces: ["base"]),
        section("air", status: .loading, workspaces: ["base"]),
        section("off", status: .off, workspaces: ["base"]),
        section("other", workspaces: ["base"]),
      ],
      selected: selected
    )

    XCTAssertEqual(
      model.menuEntries,
      [
        .sectionAction(.create(serverID: "local")),
        .workspace(reference("local", "base")),
        .workspace(reference("local", "scratch")),
        .sectionAction(.retry(serverID: "mini")),
        .workspace(reference("mini", "base")),
        .workspace(reference("mini", "api")),
        .sectionAction(.retry(serverID: "book")),
        .workspace(reference("book", "base")),
        .workspace(reference("studio", "base")),
        .workspace(reference("air", "base")),
        .sectionAction(.create(serverID: "other")),
        .workspace(reference("other", "base")),
        .footerAction(.addServer),
      ])
    XCTAssertFalse(model.canCreateOnSelectedServer)
    let api = reference("mini", "api")
    var sent: [WorkspaceSwitcherAction] = []
    for action: WorkspaceSwitcherAction in [
      .create(serverID: "mini"), .rename(api, name: "Late", graphID: nil), .delete(api, graphID: nil),
      .select(api),
    ] {
      _ = model.perform(
        action,
        dispatchRemote: { action, _ in
          sent.append(action)
          return .succeeded(ActionDispatchReceipt(actionID: "workspace.select"))
        }
      ) { request, _ in
        XCTFail("Another Mac's workspace is not this Mac's: \(request.id)")
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    }
    XCTAssertEqual(sent, [.select(api)])
    XCTAssertEqual(model.closedButtonAccessibilityTitle, "2 api, mini, Offline")
    XCTAssertEqual(model.remotes[1].accessibilityTitle, "book, Update ibùdó on book")
  }

  func testConfirmingRemoteDeleteAfterServerGoesOfflineReportsRefusalAndClosesSheet() throws {
    let workspace = reference("mini", "scratch")
    let graphID = UUID()
    let connected = WorkspaceSwitcherSection(
      id: "mini", name: "mini", status: .connected,
      workspaces: [.init(id: "scratch", name: "scratch", isDefault: false)], graphID: graphID)
    let action = WorkspaceSwitcherAction.delete(workspace, graphID: graphID)
    let prompt = ActionConfirmationPrompt(
      id: "busy-terminal", title: "Delete?", message: "Terminal running", destructive: true)
    let offline = ActionUnavailable(
      reason: "Remote server offline. Reconnect, then try again.",
      diagnosticCode: "remote_workspace_offline")
    let dispatchLocal: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult = {
      _, _ in
      XCTFail("Remote deletion reached the local dispatcher")
      return .unavailable(offline)
    }
    var state = WorkspaceSwitcherViewState()
    let initial = model(remotes: [connected]).perform(
      action, dispatchRemote: { _, _ in .requiresConfirmation(prompt) },
      dispatchLocal: dispatchLocal)
    state.finishDelete(workspace: workspace, graphID: graphID, result: initial)
    let pending = try XCTUnwrap(state.confirmation)

    let refreshed = model(remotes: [section("mini", status: .offline)])
    XCTAssertFalse(refreshed.items.contains { $0.id == workspace })
    let result = refreshed.perform(
      .delete(pending.workspace, graphID: pending.graphID),
      confirmation: .confirmed(pending.prompt.id),
      dispatchRemote: { submitted, confirmation in
        XCTAssertEqual(submitted, action)
        XCTAssertEqual(confirmation, .confirmed(prompt.id))
        return .unavailable(offline)
      },
      dispatchLocal: dispatchLocal)
    state.finishDelete(workspace: pending.workspace, graphID: pending.graphID, result: result)

    XCTAssertEqual(result, .unavailable(offline))
    XCTAssertNil(state.confirmation)
  }

  func testCreateAndRetryUseTheServerFromTheirMenuEntry() {
    let online = section("mini", workspaces: ["base"])
    let offline = section("book", status: .offline)
    let model = model(
      remotes: [online, offline],
      selected: online.rows(selected: reference("mini", "base")).first
    )
    let expected: [WorkspaceSwitcherAction] = [
      .create(serverID: "mini"), .retry(serverID: "book"), .create(serverID: "mini"),
    ]
    var actual: [WorkspaceSwitcherAction] = []
    for entry in [online.headerAction, offline.headerAction, model.footerCreate].compactMap({ $0 })
    {
      _ = model.perform(
        entry.action,
        dispatchRemote: { action, _ in
          actual.append(action)
          return .succeeded(ActionDispatchReceipt(actionID: "remote"))
        }
      ) { _, _ in
        XCTFail("Remote action reached the local dispatcher")
        return .succeeded(ActionDispatchReceipt(actionID: "local"))
      }
    }
    XCTAssertEqual(actual, expected)
  }

  func testLocalMenuKeepsFlatOrderAndDispatchesPaletteAddServerAction() {
    let model = WorkspaceSwitcherModel(
      localWorkspaces: [.init(id: "base", name: "base", isDefault: true)],
      selectedWorkspaceID: "base"
    )

    XCTAssertFalse(model.showsSectionHeaders)
    XCTAssertEqual(model.closedButtonTitle, "1 base")
    XCTAssertEqual(
      model.menuEntries,
      [
        .workspace(reference("local", "base")), .footerAction(.create(serverID: "local")),
        .footerAction(.addServer),
      ])
    _ = model.perform(model.menuEntries[2].action) { request, confirmation in
      XCTAssertEqual(request.id, "servers.add")
      XCTAssertEqual(confirmation, .none)
      return .succeeded(ActionDispatchReceipt(actionID: "servers.add"))
    }
  }

  func testClosedButtonCapsLongWorkspaceNames() {
    let offline = section("minis-office-mac", status: .offline)
    var widths: [CGFloat] = []
    for name in ["base", String(repeating: "long workspace name ", count: 8),
      String(repeating: "long workspace name ", count: 16)] {
      let remote = model(
        remotes: [offline],
        selected: WorkspaceSwitcherItem(
          id: reference(offline.id, "base"), index: 1, name: name,
          isSelected: true, isDefault: true
        )
      )
      XCTAssertEqual(remote.closedButtonTitle, "1 \(name)")
      XCTAssertEqual(remote.closedButtonAccessibilityTitle, "1 \(name), minis-office-mac, Offline")
      let view = NSHostingView(
        rootView: WorkspaceSwitcherView(model: remote) { _, _ in
          .succeeded(ActionDispatchReceipt(actionID: "test"))
        })
      widths.append(view.fittingSize.width)
    }
    XCTAssertLessThan(widths[0], widths[1])
    XCTAssertEqual(widths[1], widths[2], accuracy: 0.5)
  }

  func testOffServerShowsOffStatusWithNoWorkspaceRowsOrHeaderAction() {
    let model = model(remotes: [
      section("book", status: .off, workspaces: ["base"]),
      section("mini", status: .connected, workspaces: ["base"]),
      section("studio", status: .offline),
    ])

    XCTAssertEqual(
      model.menuEntries,
      [
        .sectionAction(.create(serverID: "local")),
        .workspace(reference("local", "base")),
        .workspace(reference("local", "scratch")),
        .sectionAction(.create(serverID: "mini")),
        .workspace(reference("mini", "base")),
        .sectionAction(.retry(serverID: "studio")),
        .footerAction(.create(serverID: "local")),
        .footerAction(.addServer),
      ])
    XCTAssertEqual(model.remotes[0].accessibilityTitle, "book, Off")
    XCTAssertNil(model.remotes[0].headerAction)
    XCTAssertTrue(model.rows(in: model.remotes[0]).isEmpty)
  }

  private func model(
    remotes: [WorkspaceSwitcherSection], selected: WorkspaceSwitcherItem? = nil
  ) -> WorkspaceSwitcherModel {
    let local = section("local", name: "This Mac", workspaces: ["base", "scratch"])
    return WorkspaceSwitcherModel(
      local: local, remotes: remotes,
      selectedItem: selected ?? local.rows(selected: reference("local", "base")).first
    )
  }

  private func section(
    _ id: String, name: String? = nil, status: WorkspaceSwitcherSection.Status = .connected,
    workspaces: [String] = []
  ) -> WorkspaceSwitcherSection {
    WorkspaceSwitcherSection(
      id: id, name: name ?? id, status: status,
      workspaces: workspaces.map { .init(id: WorkspaceID($0), name: $0, isDefault: $0 == "base") }
    )
  }

  private func reference(_ serverID: String, _ workspaceID: String) -> ServerResourceReference {
    ServerResourceReference(serverID: serverID, resourceID: workspaceID)
  }
}
