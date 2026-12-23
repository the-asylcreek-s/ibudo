import Foundation
@testable import IbudoCommands
import IbudoCore
import Testing

struct RemoteToolRootSearchSourceSwiftPMTests {
  @Test func tmuxRowsMatchConciseLocalLabelsAndSwitchAction() throws {
    let targets = [
      RemoteTmuxTarget(kind: .session, id: "$1", name: "work", subtitle: "Current session"),
      RemoteTmuxTarget(kind: .window, id: "@2", name: "editor", subtitle: "Window 2"),
      RemoteTmuxTarget(kind: .pane, id: "%2", name: "Shell title", subtitle: "Pane 1 in editor"),
      RemoteTmuxTarget(kind: .pane, id: "%1", name: "Pane 0", subtitle: "Current pane in editor"),
    ]
    let rows = RemoteToolRootSearchSource().rows(context: context(targets: targets))
    #expect(
      rows.map(\.title) == [
        "Switch to tmux session: work", "Switch to tmux window: editor",
        "Switch to tmux pane: Shell title", "Switch to tmux pane: Pane 0",
      ])
    #expect(
      rows.map(\.subtitle) == [
        "Remote · Current session", "Remote · Window 2", "Remote · Pane 1 in editor",
        "Remote · Current pane in editor",
      ])
    #expect(rows.allSatisfy { $0.primaryAction.title == "Switch" })
    let pane = try #require(rows.first { $0.title.hasSuffix("Shell title") })
    #expect(
      pane.primaryAction.payload == [
        "registration_id": .string("opaque-registration"),
        "target_kind": .string("pane"), "target_id": .string("%2"),
      ])
    #expect(
      rows.allSatisfy {
        !$0.title.contains("PRIVATE_ENDPOINT") && !($0.subtitle ?? "").contains("PRIVATE_ENDPOINT")
      })
  }

  @Test func remoteTmuxRowsRemainSearchableByRemoteSubtitle() {
    let context = context(targets: [
      RemoteTmuxTarget(kind: .pane, id: "%2", name: "Editor", subtitle: "Current pane")
    ])
    let rows = RemoteToolRootSearchSource().rows(context: context)
    #expect(rows.first?.title == "Switch to tmux pane: Editor")
    let result = RootSearchEngine().search(
      "remote", rows: rows, usage: [:],
      context: context, limit: 10)
    #expect(result.sections.flatMap(\.rows).map(\.id) == rows.map(\.id))
  }

  @Test func oldTargetWithoutSubtitleUsesSimpleKindLabel() {
    let rows = RemoteToolRootSearchSource().rows(
      context: context(targets: [
        RemoteTmuxTarget(kind: .pane, id: "%2", name: "Shell")
      ]))
    #expect(rows.first?.subtitle == "Remote · Pane")
    #expect(rows.first?.primaryAction.title == "Switch")
  }

  @Test func localPaneRowsDropTheRemotePrefix() {
    let source = RemoteToolRootSearchSource(isRemote: false)
    let tmux = source.rows(
      context: context(targets: [RemoteTmuxTarget(kind: .pane, id: "%2", name: "Shell")]))
    let nvimContext = context(targets: [], files: ["/work/src/one.txt"])
    let nvim = source.rows(context: nvimContext)
    #expect((tmux + nvim).map(\.subtitle) == ["Pane", "/work/src"])
    for (query, matches) in [("nvim", 1), ("remote", 0)] {
      let found = RootSearchEngine().search(
        RootSearchQuery(query), rows: nvim, usage: [:], context: nvimContext, limit: 20)
      #expect(found.sections.flatMap(\.rows).count == matches)
    }
  }

  @Test func nvimRowsUseBasenamesRemoteParentsAndLocalActionNames() throws {
    let rows = RemoteToolRootSearchSource().rows(
      context: context(
        targets: [],
        files: [
          "/work/src/one.txt", "/other/one.txt", "/root.txt",
        ]))
    let source = try #require(rows.first { $0.subtitle == "Remote · /work/src" })
    #expect(source.title == "one.txt")
    #expect(source.kind == .file)
    #expect(source.typeLabel == "File")
    #expect(source.primaryAction.title == "Open in nvim - Current Window")
    #expect(source.primaryAction.payload?["remote_path"] == .string("/work/src/one.txt"))
    #expect(
      source.secondaryActions.map(\.title) == [
        "Open in nvim - Vertical Split", "Open in nvim - Horizontal Split",
      ])
    #expect(rows.contains { $0.title == "one.txt" && $0.subtitle == "Remote · /other" })
    #expect(rows.contains { $0.title == "root.txt" && $0.subtitle == "Remote · /" })
    for term in ["remote", "neovim", "nvim", "/work/src/one.txt"] {
      #expect(source.searchableHaystack.contains(term))
    }
  }

  @Test func bufferAndIndexedRowOfOneFileShareAnIDThatSurvivesTheIndexAnswering() throws {
    let context = context(targets: [], files: ["/private/tmp/repo/notes.txt"])
    let buffers = RemoteToolRootSearchSource().rows(context: context)
    let files = try Self.indexedRows(["/tmp/repo/notes.txt"], root: "/tmp/repo")
    let filesScope = PaletteScopes.scope(id: "files")
    func ids(_ rows: [RootSearchRow]) -> [String] {
      RootSearchEngine().search(
        "notes", rows: rows, usage: [:], context: context, limit: 10, scope: filesScope
      ).sections.flatMap(\.rows).map(\.id)
    }

    let before = ids(buffers)
    let after = ids(buffers + files)

    #expect(before.count == 1)
    #expect(after == before)
    #expect(try #require(buffers.first).id == files[0].id)
  }

  @Test func fileResultsReplaceMatchingBuffersIncludingPrivateAlias() throws {
    let context = context(
      targets: [],
      files: [
        "/private/tmp/repo/notes.txt", "/tmp/repo/other-notes.txt", "/elsewhere/notes.txt",
      ])
    let buffers = RemoteToolRootSearchSource().rows(context: context)
    let files = try Self.indexedRows(
      ["/tmp/repo/notes.txt", "/tmp/repo/other-notes.txt"], root: "/tmp/repo")
    let rows = RootSearchEngine().search(
      "notes", rows: buffers + files, usage: [:], context: context, limit: 10,
      scope: PaletteScopes.scope(id: "files")
    ).sections.flatMap(\.rows)
    #expect(
      Set(rows.map(\.id))
        == Set(
          files.map(\.id)
            + buffers.filter {
              $0.subtitle == "Remote · /elsewhere"
            }.map(\.id)))
  }

  @Test func bufferUsageSurvivesReconnectAndIsolatesHosts() throws {
    let profile = try SSHProfile(
      displayName: "One", address: "one.example", createdAt: Date(), updatedAt: Date())
    let other = try SSHProfile(
      displayName: "Two", address: "two.example", createdAt: Date(), updatedAt: Date())
    let source = RemoteToolRootSearchSource(
      endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile)))
    let initial = source.rows(context: context(targets: [], files: ["/repo/main.swift"]))
    let reconnected = source.rows(
      context: context(targets: [], files: ["/repo/main.swift"], registrationIDs: ["new"]))
    let otherHost = RemoteToolRootSearchSource(
      endpoint: .ssh(try SSHPaneLaunchIdentity(profile: other))
    )
    .rows(context: context(targets: [], files: ["/repo/main.swift"]))
    #expect(initial.first?.id == reconnected.first?.id)
    #expect(initial.first?.usageID == reconnected.first?.usageID)
    #expect(initial.first?.usageID != otherHost.first?.usageID)
  }

  @Test func aFileOpenInTwoNeovimsGetsOneRow() {
    let rows = RemoteToolRootSearchSource().rows(
      context: context(
        targets: [], files: ["/repo/a.txt", "/repo/b.txt"], registrationIDs: ["first", "second"]))
    #expect(rows.map(\.title) == ["a.txt", "b.txt"])
    #expect(
      rows.compactMap { $0.primaryAction.payload?["registration_id"] }
        == [.string("first"), .string("first")])
  }

  private static func indexedRows(_ paths: [String], root: String) throws -> [RootSearchRow] {
    let identity = try FileSearchRootIdentity(
      workspaceID: "workspace", workspaceTabID: "tab", rootPath: root, sourcePaneContentID: "pane")
    return FileSearchRootSearchSource(
      root: identity,
      records: try paths.map { try FileSearchRecord(rootPath: root, absolutePath: $0, kind: .file) },
      forwardedNvimPayload: ["registration_id": .string("opaque-registration")]
    ).rows(context: .empty)
  }

  private func context(
    targets: [RemoteTmuxTarget], files: [String]? = nil,
    registrationIDs: [String] = ["opaque-registration"]
  ) -> RootSearchContext {
    let now = Date()
    let address = RemoteToolSessionAddress(
      remoteCapabilitySessionID: "PRIVATE_ENDPOINT_SESSION",
      paneContentID: "pane", connectionGeneration: "PRIVATE_ENDPOINT_CONNECTION")
    let registrations = registrationIDs.map { registrationID in
      RemoteToolRegistration(
        address: RemoteToolContextAddress(
          session: address,
          toolKind: files == nil ? .tmux : .nvim, toolInstanceID: "PRIVATE_ENDPOINT_INSTANCE",
          toolGeneration: 1),
        registrationID: registrationID, registrationGeneration: 1,
        capabilityID: "PRIVATE_ENDPOINT_CAPABILITY",
        tmux: files == nil
          ? RemoteTmuxIdentity(
            serverID: "PRIVATE_ENDPOINT_SERVER", sessionID: "$1", windowID: "@1", paneID: "%1",
            targets: targets) : nil,
        capabilities: files == nil ? ["tmux.select"] : ["nvim.open"],
        currentFile: files?.first, buffers: files ?? [])
    }
    let snapshot = RemoteToolProviderSnapshot(
      address: address, revision: 1, registrations: registrations, receivedAt: now)
    let resolved = ResolvedTerminalContextSnapshot(
      workspaceID: "workspace", workspaceTabID: "tab",
      paneContentID: "pane", paneKind: .sshTerminal, resolvedAt: now, remoteTools: snapshot,
      cwdSource: .tmuxActivePane)
    let captured = ActionContextSnapshot(
      deliveryTargetPane: PaneActionContext(
        id: "pane", index: 0,
        kind: .sshTerminal, title: "SSH", resolvedTerminalContext: resolved))
    return RootSearchContext(
      capturedActionContext: captured, activeContexts: [.terminalPane], paletteOpen: false)
  }
}
