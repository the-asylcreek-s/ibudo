import Foundation
import IbudoCommands
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest
@testable import IbudoCore
@testable import IbudoAppShell

@MainActor
final class RemoteFileTreeRuntimeTests: XCTestCase {
  func testRemoteListingBypassesLocalLoaderAndLocalMenus() async throws {
    let model = FileTreeRuntimeModel(
      workspaceID: "workspace", workspaceTabID: "tab",
      loader: { request in
        XCTFail("Remote path reached local loader")
        return LocalFileTreeListResult(identity: request.identity, state: .idle,
          diagnostics: LocalFileTreeDiagnostics(request: request, returnedRowCount: 0,
            totalEntryCount: 0, rowLimit: 1, isLimited: false,
            resultState: .failed, executedOnMainThread: false))
      }, traceRecorder: nil)
    model.remoteLoader = { target, request in
      await RemoteFileTreeLoader.list(target: target, request: request) { _, rpc in
        XCTAssertEqual(rpc.method, .list)
        XCTAssertEqual(rpc.root, "/remote-only")
        return .list([
          .init(name: "Sources", kind: .directory, size: 0),
          .init(name: ".hidden", kind: .file, size: 3),
          .init(name: "README.md", kind: .file, size: 12),
        ])
      }
    }
    model.retarget(target())
    let loaded = await model.loadRoot()
    XCTAssertTrue(loaded)
    let presentation = FileTreePanelModel(state: model.state)
    XCTAssertTrue(presentation.isRemote)
    XCTAssertEqual(presentation.visibleRows.map(\.entry.name), ["Sources", "README.md"])
    XCTAssertFalse(presentation.visibleCommandIDs.contains("file_tree.reveal_in_finder"))
    XCTAssertFalse(presentation.visibleCommandIDs.contains("file_tree.open_externally"))
    XCTAssertFalse(presentation.hasNvimOpenActions)
  }

  func testRemoteResultsDiscardedAfterHelperChangeAndLocalRetarget() async throws {
    for becomesLocal in [false, true] {
      let gate = ListingGate()
      let model = FileTreeRuntimeModel(workspaceID: "workspace", workspaceTabID: "tab",
        loader: { _ in fatalError("No local load expected") }, traceRecorder: nil)
      model.remoteLoader = { target, request in
        await RemoteFileTreeLoader.list(target: target, request: request) { _, _ in
          await gate.read()
        }
      }
      model.retarget(target())
      let pending = Task { await model.loadRoot() }
      while gate.continuation == nil { await Task.yield() }
      var replacement = target(helper: "replacement")
      if becomesLocal {
        replacement.remoteContext = nil
        replacement.launchIdentity = nil
      }
      model.retarget(replacement)
      gate.continuation?.resume(returning: .list([.init(name: "stale.txt", kind: .file, size: 1)]))
      let applied = await pending.value
      XCTAssertFalse(applied)
      XCTAssertEqual(model.state.directoryState, .idle)
    }
  }

  func testSamePathDifferentRemoteOwnersDoesNotRetainSelectionOrRows() async throws {
    var otherHost = target()
    otherHost.launchIdentity = .testProfile(address: "other.invalid")
    var otherPane = target()
    otherPane.sourcePaneContentID = "other-ssh"
    for other in [otherHost, otherPane] {
      let model = FileTreeRuntimeModel(workspaceID: "workspace", workspaceTabID: "tab",
        loader: { _ in fatalError("No local load expected") }, traceRecorder: nil)
      model.remoteLoader = { target, request in
        await RemoteFileTreeLoader.list(target: target, request: request) { _, _ in
          .list([.init(name: "one", kind: .directory, size: 0)])
        }
      }
      model.retarget(target())
      _ = await model.loadRoot()
      model.select("one")
      model.toggleExpansion("one")
      model.retarget(other)
      XCTAssertNil(model.state.selectedEntryID)
      XCTAssertTrue(model.state.expandedEntryIDs.isEmpty)
      XCTAssertTrue(model.state.directoryStates.isEmpty)
    }
  }

  func testRemoteTreeKeepsSelectionAcrossResourceRevisionsAndANewSession() async throws {
    let model = FileTreeRuntimeModel(workspaceID: "workspace", workspaceTabID: "tab",
      loader: { _ in fatalError("No local load expected") }, traceRecorder: nil)
    model.remoteLoader = { target, request in
      await RemoteFileTreeLoader.list(target: target, request: request) { _, _ in
        .list([.init(name: "one", kind: .directory, size: 0)])
      }
    }
    var current = target()
    model.retarget(current)
    _ = await model.loadRoot()
    model.select("one")
    model.toggleExpansion("one")
    let token = model.state.rootContext?.remoteRootID
    current.sourcePaneTitle = "Updated source"
    XCTAssertFalse(model.retarget(current))
    XCTAssertEqual(model.state.selectedEntryID, "one")
    XCTAssertTrue(model.state.expandedEntryIDs.contains("one"))
    XCTAssertEqual(model.state.rootContext?.remoteRootID, token)
    // A remote tool starting or stopping in the pane revises the resource, not the tree.
    current.providerGeneration = (current.providerGeneration ?? 0) + 1
    XCTAssertFalse(model.retarget(current))
    XCTAssertEqual(model.state.selectedEntryID, "one")
    XCTAssertEqual(model.state.rootContext?.remoteRootID, token)
    XCTAssertTrue(model.retarget(target(helper: "redeployed")))
    XCTAssertEqual(model.state.selectedEntryID, "one")
    XCTAssertTrue(model.state.expandedEntryIDs.contains("one"))
    XCTAssertNotEqual(model.state.rootContext?.remoteRootID, token)
  }

  func testTheTreeIdentityKeepsOnlyOneSSHFolderOnOneSession() throws {
    let base = target()
    func differs(_ other: FileTreeRuntimeTarget, _ message: String) {
      XCTAssertFalse(base.hasSameTreeIdentity(as: other), message)
    }

    var presentation = base
    presentation.sourcePaneTitle = "Updated"
    presentation.providerGeneration = 7
    XCTAssertTrue(base.hasSameTreeIdentity(as: presentation))
    XCTAssertFalse(base.hasSameRetargetIdentity(as: presentation), "authorisation stays strict")

    var folder = base
    folder.rootPath = "/elsewhere"
    differs(folder, "another folder")
    differs(target(helper: "redeployed"), "another helper session")
    differs(target(), "another connection generation")
    var host = base
    host.launchIdentity = .testProfile(address: "other.invalid")
    differs(host, "another host")
    var local = base
    local.remoteContext = nil
    local.launchIdentity = nil
    differs(local, "a local folder at the same path")

    // Two SSH panes on the same host and folder are two trees.
    var other = base
    other.sourcePaneContentID = "other-ssh"
    let remote = try XCTUnwrap(base.remoteContext)
    other.remoteContext = TerminalContextTarget(
      locality: .remote, paneContentID: "other-ssh", cwdSource: remote.cwdSource, path: remote.path,
      remoteConnectionGeneration: remote.remoteConnectionGeneration,
      remoteCapabilitySessionID: remote.remoteCapabilitySessionID, remoteSession: nil,
      remoteTool: nil, registrationGeneration: nil)
    differs(other, "another SSH pane")
  }

  func testRemoteRootStillRetargetsWhenTheSourcePaneChanges() async throws {
    let model = FileTreeRuntimeModel(workspaceID: "workspace", workspaceTabID: "tab",
      loader: { _ in fatalError("No local load expected") }, traceRecorder: nil)
    model.remoteLoader = { target, request in
      await RemoteFileTreeLoader.list(target: target, request: request) { _, _ in
        .list([.init(name: "one", kind: .directory, size: 0)])
      }
    }
    var current = target()
    model.retarget(current)
    _ = await model.loadRoot()
    model.toggleExpansion("one")
    let token = model.state.rootContext?.remoteRootID

    current.sourcePaneContentID = "other-ssh-pane"

    XCTAssertTrue(model.retarget(current))
    XCTAssertNotEqual(model.state.rootContext?.remoteRootID, token)
    XCTAssertEqual(model.state.rootContext?.sourcePaneContentID, "other-ssh-pane")
    XCTAssertTrue(model.state.expandedEntryIDs.isEmpty)
  }

  func testALocalAndAnSSHFolderAtOnePathKeepSeparateState() async throws {
    let model = FileTreeRuntimeModel(
      workspaceID: "workspace", workspaceTabID: "tab",
      loader: { request in
        LocalFileTreeListResult(
          identity: request.identity,
          state: loadedState(for: request, childName: "src", kind: .directory),
          diagnostics: diagnostics(for: request, state: .loaded))
      }, traceRecorder: nil)
    model.remoteLoader = { target, request in
      await RemoteFileTreeLoader.list(target: target, request: request) { _, _ in
        .list([.init(name: "one", kind: .directory, size: 0)])
      }
    }
    let local = FileTreeRuntimeTarget(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "local",
      rootPath: "/work")
    model.retarget(local)
    _ = await model.loadRoot()
    guard case .loaded(let listing, _) = model.state.directoryState, let entry = listing.entries.first
    else { return XCTFail("Expected the local listing") }
    model.toggleExpansion(entry.id)

    var remoteAtTheSamePath = target()
    remoteAtTheSamePath.rootPath = "/work"
    model.retarget(remoteAtTheSamePath)
    XCTAssertTrue(model.state.expandedEntryIDs.isEmpty)
    XCTAssertTrue(model.state.directoryStates.isEmpty)
    _ = await model.loadRoot()
    model.select("one")
    model.toggleExpansion("one")

    model.retarget(local)
    XCTAssertEqual(model.state.expandedEntryIDs, [entry.id])
    XCTAssertNil(model.state.selectedEntryID)

    model.retarget(remoteAtTheSamePath)
    XCTAssertEqual(model.state.expandedEntryIDs, ["one"])
    XCTAssertEqual(model.state.selectedEntryID, "one")
  }

  func testRemoteFailuresUseBoundedStatesWithoutPathsInDiagnostics() async throws {
    let request = LocalFileTreeListRequest(identity: try FileTreeRequestIdentity(
      workspaceID: "workspace", workspaceTabID: "tab", panelMode: .files,
      rootPath: "/remote-only", directoryPath: "/remote-only",
      sourcePaneContentID: "source", contextGeneration: .initial, requestID: "remote-one"))
    let result = await RemoteFileTreeLoader.list(target: target().remoteContext!, request: request) { _, _ in
      throw SSHRemoteFilesError.readFailure(.permissionDenied)
    }
    XCTAssertEqual(result.state, .failed(.unreadable, request.identity!))
    let json = String(decoding: try JSONEncoder().encode(result.diagnostics), as: UTF8.self)
    XCTAssertFalse(json.contains("remote-only"))
    XCTAssertFalse(json.contains("source" + "\""))
  }

  func testRemoteRootsStartFromTheConfiguredFiltersAndKeepTheTabsChoice() async throws {
    let store = FileTreeRuntimeStore(
      loader: { _ in fatalError("Local loader") }, traceRecorder: nil)
    store.filesSettings = { IbudoConfig.Files(showDotfiles: true, showNoise: true) }
    store.configureRemote(
      loader: { target, request in
        await RemoteFileTreeLoader.list(target: target, request: request) { _, _ in .list([]) }
      }, launchIdentity: { _ in SSHPaneLaunchIdentity.testProfile(address: "example.invalid") })
    await store.reconcileSelectedTab(context: actionContext(), liveTabIDs: ["tab"])
    XCTAssertEqual(store.model(for: "tab")?.state.rootContext?.isRemote, true)
    XCTAssertEqual(
      store.model(for: "tab")?.state.filters,
      FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: true))

    store.model(for: "tab")?.toggleDotfiles()
    await store.reconcileSelectedTab(
      context: actionContext(path: "/remote-only/sub"), liveTabIDs: ["tab"])
    XCTAssertEqual(store.model(for: "tab")?.state.rootContext?.rootPath, "/remote-only/sub")
    XCTAssertEqual(
      store.model(for: "tab")?.state.filters,
      FileTreeFilters(showHiddenDotfiles: false, showStaticNoise: true))
  }

  func testRemoteStoreActionsUseCapturedLocationAndRefuseLocalOpeners() async throws {
    let context = actionContext()
    var captured: RemoteFileLocation?
    var source = context.lastTerminalLikePane
    let store = FileTreeRuntimeStore(loader: { _ in fatalError("Local loader") }, traceRecorder: nil)
    store.configureRemote(loader: { target, request in
      await RemoteFileTreeLoader.list(target: target, request: request) { _, _ in
        .list([.init(name: "readme.txt", kind: .file, size: 4)])
      }
    }, launchIdentity: { _ in SSHPaneLaunchIdentity.testProfile(address: "example.invalid") },
      previewLocation: { $0 == "preview-a" ? captured : nil },
      sourceContext: { $0 == "source" ? source : nil })
    await store.reconcileSelectedTab(context: context, liveTabIDs: ["tab"])
    let open = store.openPreview(
      FileTreeActionTarget(actionID: "file_tree.open_preview", path: "/remote-only/readme.txt",
        rootPath: "/remote-only", remoteRootID: store.model(for: "tab")?.state.rootContext?.remoteRootID), context: context,
      openRemotePreview: { location, _ in captured = location; return .succeeded }) { _, _ in
        XCTFail("Remote path reached local preview action")
        return .succeeded
      }
    XCTAssertEqual(open, .succeeded)
    XCTAssertEqual(captured?.path, "/remote-only/readme.txt")
    XCTAssertEqual(captured?.sourcePaneContentID, "source")
    var previewContext = context
    previewContext.selectedPane = .init(id: "preview-a", index: 1, kind: .filePreview, title: "Preview")
    previewContext.lastTerminalLikePane = .init(id: "other-ssh")
    var moved = try XCTUnwrap(source?.resolvedTerminalContext)
    moved.remoteCWD = .init(authority: "example.invalid", path: "/unrelated", trust: .reported)
    source = .init(id: "source", resolvedTerminalContext: moved)
    await store.reconcileSelectedTab(context: previewContext, liveTabIDs: ["tab"])
    XCTAssertEqual(store.model(for: "tab")?.state.rootContext?.sourcePaneContentID, "source")
    XCTAssertEqual(store.model(for: "tab")?.state.rootContext?.rootPath, "/remote-only")
    XCTAssertEqual(store.actionAvailability(ActionRequest(id: "file_tree.refresh"), context: previewContext), .available)

    let remoteModel = FileTreePanelModel(state: store.model(for: "tab")!.state)
    let row = try XCTUnwrap(remoteModel.visibleRows.first)
    let savedRequest = remoteModel.openPreviewRequest(for: row)
    XCTAssertNotNil(savedRequest.payload["remote_root_id"])
    let staleToken = store.model(for: "tab")?.state.rootContext?.remoteRootID
    var localResolved = context.lastTerminalLikePane!.resolvedTerminalContext!
    localResolved.paneKind = .terminal
    localResolved.remoteCWD = nil
    localResolved.localCWD = "/remote-only"
    var localContext = context
    localContext.lastTerminalLikePane = .init(id: "source", resolvedTerminalContext: localResolved)
    store.model(for: "tab")!.retarget(FileTreeRuntimeTarget(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "source",
      rootPath: "/remote-only", providerGeneration: nil))
    let stale = store.openPreview(
      FileTreeActionTarget(actionID: "file_tree.open_preview", path: "/remote-only/readme.txt",
        rootPath: "/remote-only", remoteRootID: staleToken), context: localContext) { _, _ in
          XCTFail("Stale remote row reached local preview")
          return .succeeded
        }
    guard case .unavailable = stale else { return XCTFail("Stale remote row should be rejected") }

    let request = ActionRequest(id: "file_tree.reveal_in_finder")
    guard case .hidden = FileTreeActionHandlers.activeRootAvailability(request, context) else {
      return XCTFail("Remote local opener should be hidden")
    }
    var untrusted = context
    var resolved = context.lastTerminalLikePane!.resolvedTerminalContext!
    resolved.remoteCWD?.trust = .requested
    untrusted.lastTerminalLikePane = .init(id: "source", resolvedTerminalContext: resolved)
    await store.reconcileSelectedTab(context: untrusted, liveTabIDs: ["tab"])
    XCTAssertNil(store.model(for: "tab")?.state.rootContext)
  }

  /// A preview recovered to an SSH pane in another tab lists and acts on that pane's folder in the
  /// tab that shows the preview.
  func testAPreviewWhoseSSHPaneIsInAnotherTabKeepsItsTreeInItsOwnTab() async throws {
    let source = actionContext()
    let launch = SSHPaneLaunchIdentity.testProfile(address: "example.invalid")
    let location = try RemoteFileLocation(
      sourcePaneContentID: "source", launchIdentity: launch, rootPath: "/remote-only",
      path: "/remote-only/readme.txt")
    var context = source
    context.workspaceTab = .init(id: "preview-tab", index: 1, title: "Preview")
    context.selectedPane = .init(id: "preview", index: 0, kind: .filePreview, title: "Preview")
    context.lastTerminalLikePane = nil
    let store = FileTreeRuntimeStore(loader: { _ in fatalError("Local loader") }, traceRecorder: nil)
    store.configureRemote(
      loader: { target, request in
        await RemoteFileTreeLoader.list(target: target, request: request) { _, _ in
          .list([.init(name: "readme.txt", kind: .file, size: 4)])
        }
      }, launchIdentity: { _ in launch },
      previewLocation: { $0 == "preview" ? location : nil },
      sourceContext: { $0 == "source" ? source.lastTerminalLikePane : nil })

    await store.reconcileSelectedTab(context: context, liveTabIDs: ["tab", "preview-tab"])

    let state = try XCTUnwrap(store.model(for: "preview-tab")?.state)
    XCTAssertEqual(state.rootContext?.workspaceTabID, "preview-tab")
    XCTAssertEqual(
      FileTreePanelModel(state: state).visibleRows.map(\.entry.name), ["readme.txt"])
    let refresh = store.refresh(
      FileTreeActionTarget(
        actionID: "file_tree.refresh", rootPath: "/remote-only",
        remoteRootID: state.rootContext?.remoteRootID), context: context)
    XCTAssertEqual(refresh, .succeeded)
  }

  // MARK: Link rows

  @MainActor
  private final class LinkTreeProbe {
    var methods: [SSHRemoteFilesMethod] = []
    var resolveRequests: [SSHRemoteFilesRequest] = []
    var opened: [RemoteFileLocation] = []
    var listingFails = false
  }

  /// A tree rooted at `/remote-only` listing a link row, a link to a folder and a folder.
  private func makeLinkTree(
    _ probe: LinkTreeProbe,
    resolve: @escaping @MainActor @Sendable (SSHRemoteFilesRequest) throws -> SSHRemoteFilesResponse
  ) async -> (FileTreeRuntimeStore, ActionContextSnapshot) {
    let context = actionContext()
    let store = FileTreeRuntimeStore(loader: { _ in fatalError("Local loader") }, traceRecorder: nil)
    store.configureRemote(
      loader: { target, request in
        await RemoteFileTreeLoader.list(target: target, request: request) { _, rpc in
          probe.methods.append(rpc.method)
          if probe.listingFails { throw SSHRemoteFilesError.unavailable }
          return .list([
            .init(name: "folder", kind: .directory, size: 0),
            .init(name: "dirlink", kind: .symlink, size: 6),
            .init(name: "link.txt", kind: .symlink, size: 8),
          ])
        }
      },
      resolver: { _, rpc in
        probe.methods.append(rpc.method)
        // The tree's own root is asked alongside the link and resolves to itself.
        if rpc.path == rpc.root { return .resolve(path: rpc.root, kind: .directory) }
        probe.resolveRequests.append(rpc)
        return try resolve(rpc)
      },
      launchIdentity: { _ in SSHPaneLaunchIdentity.testProfile(address: "example.invalid") },
      sourceContext: { $0 == "source" ? context.lastTerminalLikePane : nil })
    await store.reconcileSelectedTab(context: context, liveTabIDs: ["tab"])
    return (store, context)
  }

  private func openRow(
    _ name: String, in store: FileTreeRuntimeStore, context: ActionContextSnapshot,
    probe: LinkTreeProbe
  ) {
    let result = store.openPreview(
      FileTreeActionTarget(
        actionID: "file_tree.open_preview", path: "/remote-only/" + name, rootPath: "/remote-only",
        remoteRootID: store.model(for: "tab")?.state.rootContext?.remoteRootID),
      context: context,
      openRemotePreview: { location, _ in probe.opened.append(location); return .succeeded }
    ) { _, _ in
      XCTFail("Remote path reached local preview action")
      return .succeeded
    }
    XCTAssertEqual(result, .succeeded)
  }

  private func waitForOpen(_ probe: LinkTreeProbe) async throws {
    for _ in 0..<200 {
      if !probe.opened.isEmpty { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("The link row was not opened")
  }

  func testOpeningARemoteLinkRowPreviewsItsTarget() async throws {
    for (target, root) in [
      ("/remote-only/src/real.txt", "/remote-only"), ("/nix/store/abc/conf", "/nix/store/abc"),
    ] {
      let probe = LinkTreeProbe()
      let (store, context) = await makeLinkTree(probe) { _ in .resolve(path: target, kind: .file) }
      openRow("link.txt", in: store, context: context, probe: probe)
      try await waitForOpen(probe)
      XCTAssertEqual(probe.opened.map(\.path), [target])
      XCTAssertEqual(probe.opened.map(\.rootPath), [root])
      XCTAssertEqual(probe.resolveRequests.map(\.method), [.resolve])
      XCTAssertEqual(probe.resolveRequests.map(\.path), ["/remote-only/link.txt"])
      XCTAssertEqual(probe.resolveRequests.map(\.root), ["/remote-only"])
    }
  }

  func testARemoteLinkRowThatCannotBeFollowedOpensAsListedWithoutExpanding() async throws {
    let answers: [@Sendable () throws -> SSHRemoteFilesResponse] = [
      { .resolve(path: "/srv/folder", kind: .directory) },
      { throw SSHRemoteFilesError.readFailure(.notFound) },
      { throw SSHRemoteFilesError.unavailable },  // A helper that predates fs.resolve.
    ]
    for answer in answers {
      let probe = LinkTreeProbe()
      let (store, context) = await makeLinkTree(probe) { _ in try answer() }
      openRow("dirlink", in: store, context: context, probe: probe)
      try await waitForOpen(probe)
      // The preview opens the row as listed and shows why it cannot be read.
      XCTAssertEqual(probe.opened.map(\.path), ["/remote-only/dirlink"])
      XCTAssertEqual(probe.opened.map(\.rootPath), ["/remote-only"])
      XCTAssertEqual(store.model(for: "tab")?.state.expandedEntryIDs.isEmpty, true)
    }
  }

  func testListingAndExpandingNeverResolveALink() async throws {
    let probe = LinkTreeProbe()
    let (store, context) = await makeLinkTree(probe) { _ in
      XCTFail("A listing resolved a link")
      throw SSHRemoteFilesError.unavailable
    }
    let model = try XCTUnwrap(store.model(for: "tab"))
    XCTAssertEqual(probe.methods, [.list])
    // Expanding a folder, and asking for the contents of a link to one, only list.
    let folder = try XCTUnwrap(model.state.directoryStates.values.lazy.compactMap { state -> FileTreeEntry? in
      guard case .loaded(let listing, _) = state else { return nil }
      return listing.entries.first { $0.name == "folder" }
    }.first)
    model.toggleExpansion(folder.id)
    await model.loadOpenedDirectory(path: "/remote-only/folder")
    await model.loadOpenedDirectory(path: "/remote-only/dirlink")
    await model.refresh(path: "/remote-only")
    XCTAssertFalse(probe.methods.isEmpty)
    XCTAssertTrue(probe.methods.allSatisfy { $0 == .list })
    XCTAssertTrue(probe.resolveRequests.isEmpty)
    _ = context
  }

  func testRestoredRemoteRowsOpenAndExpandBeforeTheHostAnswersAgain() async throws {
    let probe = LinkTreeProbe()
    let (store, context) = await makeLinkTree(probe) { _ in
      .resolve(path: "/remote-only/real.txt", kind: .file)
    }
    store.model(for: "tab")?.select("link.txt")
    store.removeAll()
    probe.listingFails = true
    await store.reconcileSelectedTab(context: context, liveTabIDs: ["tab"])
    let model = try XCTUnwrap(store.model(for: "tab"))
    XCTAssertEqual(model.state.selectedEntryID, "link.txt")
    guard case .loaded(_, let identity) = model.state.directoryState else {
      return XCTFail("Expected the remembered rows")
    }
    // Traces leave remote paths out by this prefix.
    XCTAssertTrue(identity.requestID.rawValue.hasPrefix("remote-"))
    openRow("link.txt", in: store, context: context, probe: probe)
    try await waitForOpen(probe)
    XCTAssertEqual(probe.opened.map(\.path), ["/remote-only/real.txt"])
    openRow("folder", in: store, context: context, probe: probe)
    XCTAssertEqual(model.state.expandedEntryIDs, ["folder"])
  }

  // MARK: A dropped SSH connection

  @MainActor
  private final class DroppingHost {
    var reportsCWD = true
    var listing = ["a.txt"]
    var holdsNextRead = false
    let gate = ListingGate()

    var record: PaneContentRecord {
      PaneContentRecord(
        id: "source", displayIndex: 0, kind: .sshTerminal,
        sshTerminalContext: .init(
          launchIdentity: .testProfile(address: "example.invalid"),
          reportedRemoteCWD: reportsCWD
            ? .init(authority: "example.invalid", path: "/remote-only", trust: .reported) : nil,
          serverResource: ServerSSHConnectionResource(
            owner: ServerIdentity(serverID: "server", epoch: "run"),
            connectionID: UUID().uuidString, generation: UUID().uuidString, terminalID: "ssh-1",
            profileID: UUID().uuidString, profileRevision: 1),
          connection: SSHConnectionRowState(state: .connected)),
        fallbackTitle: "SSH")
    }
  }

  func testADroppedSSHTreeStaysListedRefusesAFilterToggleAndRereadsOnReconnect() async throws {
    let host = DroppingHost()
    let store = FileTreeRuntimeStore(
      loader: { _ in fatalError("Local loader") }, traceRecorder: nil)
    store.configureRemote(
      loader: { target, request in
        await RemoteFileTreeLoader.list(target: target, request: request) { _, rpc in
          if host.holdsNextRead {
            host.holdsNextRead = false
            return await host.gate.read()
          }
          if rpc.path != "/remote-only" {
            return .list([.init(name: "main.swift", kind: .file, size: 1)])
          }
          return .list(
            [.init(name: "Sources", kind: .directory, size: 0)]
              + host.listing.map { .init(name: $0, kind: .file, size: 1) })
        }
      }, launchIdentity: { _ in .testProfile(address: "example.invalid") })
    store.configurePanes { $0 == "source" ? host.record : nil }
    let connected = actionContext()
    await store.reconcileSelectedTab(context: connected, liveTabIDs: ["tab"])
    let model = try XCTUnwrap(store.model(for: "tab"))
    model.toggleExpansion("Sources")
    await model.loadOpenedDirectory(path: "/remote-only/Sources")
    func rows() -> [String] {
      FileTreePanelModel(state: model.state).visibleRows.map(\.entry.name)
    }
    let listed = ["Sources", "main.swift", "a.txt"]
    XCTAssertEqual(rows(), listed)

    host.holdsNextRead = true
    let late = Task { await model.refresh(path: "/remote-only") }
    while host.gate.continuation == nil { await Task.yield() }
    host.reportsCWD = false
    var dropped = connected
    var resolved = try XCTUnwrap(connected.lastTerminalLikePane?.resolvedTerminalContext)
    resolved.remoteCWD = nil
    dropped.selectedPane = .init(
      id: "source", index: 0, kind: .sshTerminal, title: "SSH", resolvedTerminalContext: resolved)
    dropped.lastTerminalLikePane = .init(id: "source", resolvedTerminalContext: resolved)
    await store.reconcileSelectedTab(context: dropped, liveTabIDs: ["tab"])

    XCTAssertEqual(rows(), listed)
    let warning = makeFileTreePanelPresentation(
      treeState: model.state, searchSnapshot: nil, searchWorkIdentities: [])
    XCTAssertEqual(warning.compactFailure?.title, "Remote unavailable")
    XCTAssertFalse(warning.isRefreshing)
    let toggled = store.toggleDotfiles(
      FileTreeActionTarget(actionID: "file_tree.toggle_dotfiles"), context: dropped)
    guard case .unavailable = toggled else { return XCTFail("\(toggled)") }
    XCTAssertEqual(rows(), listed)
    host.gate.continuation?.resume(
      returning: .list([.init(name: "late.txt", kind: .file, size: 1)]))
    host.gate.continuation = nil
    let applied = await late.value
    XCTAssertFalse(applied)
    XCTAssertEqual(rows(), listed)

    host.reportsCWD = true
    host.listing = ["b.txt"]
    host.holdsNextRead = true
    let reconnected = actionContext()
    let reconcile = Task {
      await store.reconcileSelectedTab(context: reconnected, liveTabIDs: ["tab"])
    }
    while host.gate.continuation == nil { await Task.yield() }
    XCTAssertEqual(rows(), listed)
    host.gate.continuation?.resume(
      returning: .list([
        .init(name: "Sources", kind: .directory, size: 0),
        .init(name: "b.txt", kind: .file, size: 1),
      ]))
    await reconcile.value
    XCTAssertEqual(rows(), ["Sources", "main.swift", "b.txt"])
    XCTAssertTrue(model.state.refreshFailures.isEmpty)
  }

  private func actionContext(path: String = "/remote-only") -> ActionContextSnapshot {
    let resolved = ResolvedTerminalContextSnapshot(
      workspaceID: "workspace", workspaceTabID: "tab", paneContentID: "source",
      paneKind: .sshTerminal, resolvedAt: Date(),
      remoteConnectionGeneration: SSHCapabilityConnectionGeneration(),
      remoteCapabilitySessionID: "helper",
      remoteCWD: RemoteLocation(authority: "example.invalid", path: path, trust: .reported),
      cwdSource: .sshRemote)
    return ActionContextSnapshot(
      workspace: .init(id: "workspace", index: 0, name: "Test"),
      workspaceTab: .init(id: "tab", index: 0, title: "Test"),
      selectedPane: .init(id: "source", index: 0, kind: .sshTerminal, title: "SSH", resolvedTerminalContext: resolved),
      lastTerminalLikePane: .init(id: "source", resolvedTerminalContext: resolved),
      activePanelMode: .files)
  }

  private func target(helper: String = "helper") -> FileTreeRuntimeTarget {
    FileTreeRuntimeTarget(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "source",
      sourcePaneTitle: "SSH", sourcePaneIndex: 1, rootPath: "/remote-only",
      remoteContext: TerminalContextTarget(
        locality: .remote, paneContentID: "source", cwdSource: .sshRemote, path: "/remote-only",
        remoteConnectionGeneration: SSHCapabilityConnectionGeneration(),
        remoteCapabilitySessionID: helper, remoteSession: nil, remoteTool: nil,
        registrationGeneration: nil),
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.invalid"))
  }

  @MainActor
  private final class ListingGate {
    var continuation: CheckedContinuation<SSHRemoteFilesResponse, Never>?
    func read() async -> SSHRemoteFilesResponse {
      await withCheckedContinuation { continuation = $0 }
    }
  }
}
