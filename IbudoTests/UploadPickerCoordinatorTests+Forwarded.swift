import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
@testable import IbudoTerminalRuntime
import XCTest

extension UploadPickerCoordinatorTests {
  func testServerOriginUsesItsLaunchFolderAndCanSwitchDestinations() async throws {
    let (graph, fixture, pane) = try await makeServer("x")
    defer { graph.retire() }
    let parent = makeParent()
    defer { parent.orderOut(nil) }
    let coordinator = makeCoordinator()
    graph.isDisplayed = true
    graph.prepareUploadPicker = { request, context in
      guard let origin = graph.uploadPickerOrigin(request, context: context) else { return nil }
      return {
        Task {
          await coordinator.present(
            context: context, parent: parent, origin: origin,
            servers: [graph.copyPickerServer(origin: origin, isCurrent: { graph.servicesAvailable })])
        }
      }
    }
    let stale = ActionRequest(id: "ssh.upload_files", payload: ["pane_id": .string("stale-pane")])
    if case .unavailable = graph.dispatch(stale) {} else { XCTFail("Accepted a stale pane") }
    XCTAssertNil(coordinator.model)
    guard case .succeeded = graph.dispatch(ActionRequest(id: "ssh.upload_files"))
    else { return XCTFail("Copy action unavailable") }
    try await waitUntil { coordinator.model?.target.children["/owner/launch"] != nil }
    let model = try XCTUnwrap(coordinator.model)
    XCTAssertEqual(model.source.endpoint, .local)
    XCTAssertEqual(model.target.endpoint, .server("x"))
    XCTAssertEqual(model.launchDestinationFolder, "/owner/launch")
    XCTAssertEqual(model.target.children["/owner/launch"]?.first?.path, "/owner/launch/x-child")
    model.chooseDestination(.local)
    XCTAssertEqual(model.target.endpoint, .local)
    XCTAssertFalse(model.canUpload)
    model.chooseDestination(.server("x"), initialFolder: "/owner/launch")
    try await waitUntil { model.target.children["/owner/launch"] != nil }

    let bytes = try await startCopy(in: model)
    graph.isDisplayed = false
    model.target.navigate("/another-folder")
    model.retryFailed()
    try await waitUntil { !model.running }
    XCTAssertEqual(model.results.first?.result?.path, "/owner/launch/from-book.txt")
    let destinations = await fixture.destinations
    let received = await fixture.completed
    let terminals = await fixture.terminals
    XCTAssertEqual(terminals, [pane.rawValue, pane.rawValue, pane.rawValue])
    XCTAssertEqual(destinations, ["/owner/launch", "/owner/launch"])
    XCTAssertEqual(received, bytes)
    let batch = model.batchID
    XCTAssertTrue(coordinator.reveal(pickerID: model.id, batchID: batch))
    await model.uploadMore()
    XCTAssertFalse(coordinator.reveal(pickerID: model.id, batchID: batch))
    XCTAssertTrue(coordinator.reveal(pickerID: model.id, batchID: model.batchID))
    await coordinator.shutdown()
    graph.prepareUploadPicker = { _, _ in nil }
  }

  func testMacAndOtherServerOriginsSendListingAndBytesToSelectedOwner() async throws {
    for fromServer in [false, true] {
      let (x, destination, xPane) = try await makeServer("x")
      let (y, invoking, yPane) = try await makeServer("y")
      defer { x.retire(); y.retire() }
      XCTAssertEqual(xPane, yPane)
      let parent = makeParent()
      defer { parent.orderOut(nil) }
      let coordinator = makeCoordinator()
      // Invoke from a pane without a location. X and Y expose the same paths and pane IDs.
      let origin = UploadPickerOrigin(owner: fromServer ? .server("y") : .local, pane: nil)
      await coordinator.present(
        context: ActionContextSnapshot(), parent: parent, origin: origin,
        servers: [x.copyPickerServer(origin: origin, isCurrent: { x.servicesAvailable }),
                  y.copyPickerServer(origin: origin, isCurrent: { y.servicesAvailable })])
      let model = try XCTUnwrap(coordinator.model)
      XCTAssertEqual(model.target.endpoint, origin.owner.filesystem)
      try await waitUntil { model.target.children[model.target.root] != nil }
      let priorCalls = await invoking.calls
      model.chooseDestination(.server("x"), initialFolder: "/owner/launch")
      try await waitUntil { model.target.children["/owner/launch"] != nil }
      XCTAssertEqual(model.target.children["/owner/launch"]?.first?.name, "x-child")
      let bytes = try await startCopy(in: model)
      model.retryFailed()
      try await waitUntil { !model.running }
      let received = await destination.completed
      let paths = await destination.destinations
      let calls = await invoking.calls
      XCTAssertEqual(received, bytes)
      XCTAssertEqual(paths, ["/owner/launch", "/owner/launch"])
      XCTAssertEqual(calls, priorCalls)
      XCTAssertFalse(calls.contains { $0.hasPrefix("files.upload.") })
      await coordinator.shutdown()
    }
  }

  func testRetiredServerCannotBrowseOrRetryThroughAnotherOwner() async throws {
    let (x, destination, _) = try await makeServer("x")
    let (y, other, _) = try await makeServer("y")
    defer { x.retire(); y.retire() }
    let origin = UploadPickerOrigin(owner: .local, pane: nil)
    let parent = makeParent()
    defer { parent.orderOut(nil) }
    let coordinator = makeCoordinator()
    await coordinator.present(
      context: ActionContextSnapshot(), parent: parent, origin: origin,
      servers: [x.copyPickerServer(origin: origin, isCurrent: { x.servicesAvailable }),
                y.copyPickerServer(origin: origin, isCurrent: { y.servicesAvailable })])
    let model = try XCTUnwrap(coordinator.model)
    model.chooseDestination(.server("x"), initialFolder: "/owner/launch")
    try await waitUntil { model.target.children["/owner/launch"] != nil }
    _ = try await startCopy(in: model)
    model.target.navigate("/paused")
    try await destination.waitForPausedListing()
    let priorCalls = await destination.calls
    x.suspend()
    await destination.releaseListing()
    try await waitUntil { model.target.errors["/paused"] != nil }
    XCTAssertNil(model.target.children["/paused"])
    XCTAssertEqual(model.target.errors["/paused"], SSHFileUploadError.staleSession.uploadPickerMessage)
    model.target.navigate("/another-folder")
    try await waitUntil { model.target.errors["/another-folder"] != nil }
    XCTAssertNil(model.target.children["/another-folder"])
    model.retryFailed()
    try await waitUntil { !model.running }
    XCTAssertEqual(model.results.first?.error, .staleSession)
    XCTAssertTrue(model.retryable.isEmpty)
    let calls = await destination.calls
    let unrelatedCalls = await other.calls
    XCTAssertEqual(calls, priorCalls)
    XCTAssertTrue(unrelatedCalls.isEmpty)
    await coordinator.shutdown()
  }

  func testMacCopiesToHostWithoutAnyTerminalAttachment() async throws {
    let (x, destination) = try await makeHost("x")
    let (other, unrelated) = try await makeHost("other", supportsHostUpload: false)
    defer { x.retire(); other.retire() }
    let (coordinator, parent, model) = try await presentHosts([x, other])
    defer { parent.orderOut(nil) }
    let folder = try makeCopyFolder()
    let file = folder.appendingPathComponent("from-book.txt")
    let bytes = hostBytes
    XCTAssertEqual(
      model.endpoints.disabledReason(for: .server("other"), asSource: false),
      "Update ibùdó on this server to copy files.")
    try bytes.write(to: file)
    addTeardownBlock { try FileManager.default.removeItem(at: file) }
    model.source.navigate(folder.path)
    model.chooseDestination(.server("x"), initialFolder: "/owner/launch")
    try await copyFile(in: model, from: folder.path, to: "/owner/launch")
    XCTAssertEqual(model.results.first?.result?.outcome, .uploaded)
    let calls = await destination.calls
    let received = await destination.completed
    let unrelatedCalls = await unrelated.calls
    XCTAssertTrue(calls.contains("files.upload.beginHost"))
    XCTAssertFalse(calls.contains("files.upload.begin"))
    XCTAssertEqual(received, bytes)
    XCTAssertTrue(unrelatedCalls.isEmpty)
    await coordinator.shutdown()
  }

  func testCopiesServerFileToMac() async throws {
    let (x, source) = try await makeHost("x", bytes: hostBytes)
    defer { x.retire() }
    let (coordinator, parent, model) = try await presentHosts([x])
    defer { parent.orderOut(nil) }
    let folder = try makeCopyFolder()
    model.target.navigate(folder.path)
    model.chooseSource(.server("x"))
    try await copyFile(in: model, from: "/owner", to: folder.path)
    XCTAssertEqual(model.results.first?.result?.outcome, .uploaded)
    let file = folder.appendingPathComponent("from-book.txt")
    addTeardownBlock {
      if FileManager.default.fileExists(atPath: file.path) {
        try FileManager.default.removeItem(at: file)
      }
    }
    XCTAssertEqual(try Data(contentsOf: file), hostBytes)
    let reads = await source.readPaths
    XCTAssertFalse(reads.isEmpty)
    XCTAssertTrue(reads.allSatisfy { $0 == "/owner/from-book.txt" })
    await coordinator.shutdown()
  }

  func testCopiesServerFileToSelectedHostIncludingSameOwner() async throws {
    for destinationID in ["y", "x"] {
      let (x, source) = try await makeHost("x", bytes: hostBytes)
      let (y, other) = try await makeHost("y", bytes: Data(repeating: 7, count: hostBytes.count))
      defer { x.retire(); y.retire() }
      let (coordinator, parent, model) = try await presentHosts([x, y])
      defer { parent.orderOut(nil) }
      model.chooseDestination(.server(destinationID), initialFolder: "/owner")
      model.chooseSource(.server("x"))
      try await copyFile(in: model, from: "/owner", to: "/owner")
      XCTAssertEqual(model.results.first?.result?.path, "/owner/from-book (1).txt")
      let writer = destinationID == "x" ? source : other
      let received = await writer.completed
      let destinations = await writer.destinations
      let otherReads = await other.readPaths
      let sourceReads = await source.readPaths
      let sourceWrites = await source.destinations
      XCTAssertEqual(received, hostBytes)
      XCTAssertEqual(destinations, ["/owner"])
      XCTAssertTrue(otherReads.isEmpty)
      XCTAssertFalse(sourceReads.isEmpty)
      XCTAssertTrue(sourceReads.allSatisfy { $0 == "/owner/from-book.txt" })
      XCTAssertEqual(sourceWrites, destinationID == "x" ? ["/owner"] : [])
      await coordinator.shutdown()
    }
  }

  func testChangedSourceOrStaleOwnerReleasesHostUpload() async throws {
    for staleOwner in [nil, "x", "y"] as [String?] {
      let (x, source) = try await makeHost(
        "x", bytes: Data(repeating: 7, count: (1 << 20) + 1), holdSecondChunk: true)
      let (y, writer) = try await makeHost("y")
      defer { x.retire(); y.retire() }
      let (coordinator, parent, model) = try await presentHosts([x, y])
      defer { parent.orderOut(nil) }
      model.chooseDestination(.server("y"), initialFolder: "/owner")
      model.chooseSource(.server("x"))
      try await selectFile(in: model, from: "/owner", to: "/owner")
      model.upload()
      try await source.waitForPausedRead()
      if staleOwner == "x" { x.retire() }
      if staleOwner == "y" { y.suspend() }
      await source.releaseRead(changed: staleOwner == nil)
      try await waitUntil { !model.running }
      XCTAssertEqual(model.results.first?.error, staleOwner == nil ? .sourceChanged : .staleSession)
      let methods = await writer.calls.filter { $0.hasPrefix("files.upload.") }
      XCTAssertEqual(methods, ["files.upload.beginHost", "files.upload.append", "files.upload.release"])
      XCTAssertTrue(model.retryable.isEmpty)
      await coordinator.shutdown()
      try await waitUntil { coordinator.model == nil }
    }
  }

  func testMacUploadsToSSHOwnedByServerAndUsesOnlyThatOwnersSSHWriter() async throws {
    let (x, host, ssh) = try await makeSSHOwner("x")
    let (stale, _, disconnected) = try await makeSSHOwner("stale")
    await disconnected.simulateClosedConnection()
    defer { x.retire(); stale.retire() }
    let (coordinator, parent, model) = try await presentHosts([x, stale])
    defer { parent.orderOut(nil) }
    let folder = try makeCopyFolder()
    let file = folder.appendingPathComponent("from-book.txt")
    try hostBytes.write(to: file)
    addTeardownBlock { try FileManager.default.removeItem(at: file) }
    let endpoint = CopyPickerEndpoint.ssh(.server("x"), "ssh-copy-pane")
    XCTAssertNotNil(model.endpoints[endpoint])
    let staleEndpoint = CopyPickerEndpoint.ssh(.server("stale"), "ssh-copy-pane")
    XCTAssertNil(model.endpoints[staleEndpoint])
    model.source.navigate(folder.path)
    model.chooseDestination(endpoint)
    try await copyFile(in: model, from: folder.path, to: "/ssh-home")
    let completed = await ssh.completedUploads
    let hostCalls = await host.calls
    XCTAssertEqual(completed, [hostBytes])
    XCTAssertTrue(hostCalls.isEmpty)
    XCTAssertEqual(model.results.first?.result?.path, "/ssh-home/from-book.txt")
    await coordinator.shutdown()
  }

  func testServerSSHDownloadsToMacAndRelaysToItsOwningFilesystem() async throws {
    for toHost in [false, true] {
      let (x, host, ssh) = try await makeSSHOwner("x", bytes: hostBytes)
      defer { x.retire() }
      let (coordinator, parent, model) = try await presentHosts([x])
      defer { parent.orderOut(nil) }
      let folder = try makeCopyFolder()
      let target = toHost ? "/owner" : folder.path
      if toHost { model.chooseDestination(.server("x")) } else { model.target.navigate(target) }
      model.chooseSource(.ssh(.server("x"), "ssh-copy-pane"))
      try await copyFile(in: model, from: "/ssh-home", to: target)
      XCTAssertNil(model.results.first?.error)
      XCTAssertEqual(model.results.first?.result?.outcome, .uploaded)
      if toHost {
        let completed = await host.completed
        XCTAssertEqual(completed, hostBytes)
      } else {
        let file = folder.appendingPathComponent("from-book.txt")
        addTeardownBlock {
          if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
          }
        }
        XCTAssertEqual(try Data(contentsOf: file), hostBytes)
      }
      let writes = await ssh.uploads
      let reads = await ssh.fileRequests
      XCTAssertTrue(writes.isEmpty)
      XCTAssertTrue(reads.contains("fs.read:/ssh-home/from-book.txt"))
      await coordinator.shutdown()
    }
  }

  func testServerSSHRelaysToMacOwnedSSHAndReleasesWhenSourceChanges() async throws {
    for changed in [false, true] {
      let (x, _, ssh) = try await makeSSHOwner("x", bytes: hostBytes, changeDuringCopy: changed)
      let (mac, host, destination) = try await makeSSHOwner("mac")
      defer { x.retire(); mac.retire() }
      let localInventory = ManagedSSHCopyInventory(
        service: ServerSSHService(client: mac.serviceClient), workspaceStore: mac.workspaceStore,
        isCurrent: { mac.servicesAvailable })
      let localPane: PaneContentID = "ssh-copy-pane"
      let entries = try await localInventory.endpoints()
      XCTAssertEqual(entries.first?.paneID, localPane)
      XCTAssertTrue(localInventory.matches(localPane, profileID: OwnerPaneService.profileID))
      let (coordinator, parent, model) = try await presentHosts([x], localSSH: localInventory)
      defer { parent.orderOut(nil) }
      let localEndpoint = CopyPickerEndpoint.remote(localPane)
      XCTAssertNil(model.endpoints.disabledReason(for: localEndpoint, asSource: true))
      XCTAssertNil(model.endpoints.disabledReason(for: localEndpoint, asSource: false))
      // Give both SSH owners the same pane ID and use the same path on both.
      model.chooseDestination(.remote("ssh-copy-pane"))
      model.chooseSource(.ssh(.server("x"), "ssh-copy-pane"))
      try await copyFile(in: model, from: "/ssh-home", to: "/ssh-home")
      let writes = await destination.uploads
      let received = await destination.completedUploads
      let sourceWrites = await ssh.uploads
      let hostCalls = await host.calls
      XCTAssertTrue(sourceWrites.isEmpty)
      XCTAssertTrue(hostCalls.isEmpty)
      if changed {
        XCTAssertEqual(model.results.first?.error, .sourceChanged)
        XCTAssertEqual(writes, ["ssh.upload.begin", "ssh.upload.append", "ssh.upload.cancel", "ssh.upload.release"])
      } else {
        XCTAssertNil(model.results.first?.error)
        XCTAssertEqual(received, [hostBytes])
        XCTAssertEqual(
          writes, ["ssh.upload.begin", "ssh.upload.append", "ssh.upload.commit", "ssh.upload.release"])
      }
      await coordinator.shutdown()
    }
  }

  func testExplicitMacManagedSSHFolderOpensWithoutARegistrySession() async throws {
    let (mac, _, _) = try await makeSSHOwner("mac")
    defer { mac.retire() }
    let inventory = ManagedSSHCopyInventory(
      service: ServerSSHService(client: mac.serviceClient), workspaceStore: mac.workspaceStore,
      isCurrent: { mac.servicesAvailable })
    let parent = makeParent()
    defer { parent.orderOut(nil) }
    let coordinator = makeCoordinator()
    let origin = UploadPickerOrigin(
      owner: .local, pane: nil, explicitPane: "ssh-copy-pane",
      profileID: OwnerPaneService.profileID, folder: "/chosen")
    await coordinator.present(
      context: ActionContextSnapshot(), parent: parent, origin: origin, localSSH: inventory)
    let model = try XCTUnwrap(coordinator.model)
    try await waitUntil { model.target.children["/chosen"] != nil }
    XCTAssertEqual(model.target.endpoint, .remote("ssh-copy-pane"))
    XCTAssertEqual(model.target.folder, "/chosen")
    await coordinator.shutdown()
  }

  func testSSHSessionsThatCannotBeListedLeaveARowThatSaysSo() async throws {
    let (mac, _, _) = try await makeSSHOwner("mac")
    let inventory = ManagedSSHCopyInventory(
      service: ServerSSHService(client: mac.serviceClient), workspaceStore: mac.workspaceStore,
      isCurrent: { false })
    let (coordinator, parent, model) = try await presentHosts([], localSSH: inventory)
    XCTAssertNotNil(model.endpoints.disabledReason(for: .ssh(.local, "unlisted-ssh"), asSource: false))
    parent.orderOut(nil)
    mac.retire()
    await coordinator.shutdown()
  }

  func testRetryingAManagedSSHPaneRestartsAnUnavailableHelper() async throws {
    let (mac, _, ssh) = try await makeSSHOwner("mac")
    defer { mac.retire() }
    await ssh.publishSSH(state: "connected", helper: "unavailable", milestones: [])
    let inventory = ManagedSSHCopyInventory(
      service: ServerSSHService(client: mac.serviceClient), workspaceStore: mac.workspaceStore,
      isCurrent: { mac.servicesAvailable })
    let (coordinator, parent, model) = try await presentHosts([], localSSH: inventory)
    defer { parent.orderOut(nil) }
    let pane = CopyPickerEndpoint.remote("ssh-copy-pane")
    XCTAssertNil(model.endpoints.disabledReason(for: pane, asSource: false))
    let folder = try makeCopyFolder()
    try hostBytes.write(to: folder.appendingPathComponent("file.bin"))
    model.source.navigate(folder.path)

    model.chooseDestination(pane)
    try await waitUntil { model.target.error != nil && model.target.error != "Loading home…" }
    XCTAssertEqual(model.target.error, SSHFileUploadError.helperUnavailable.uploadPickerMessage)
    XCTAssertFalse(model.canUpload)
    let retries = await ssh.helperRetries
    XCTAssertEqual(retries, 1)

    // The owner restarted the helper, so the dialog's Retry now reaches it.
    model.chooseDestination(pane)
    try await selectFile(in: model, from: folder.path, to: "/ssh-home")
    XCTAssertNil(model.target.error)
    XCTAssertTrue(model.canUpload)
    await coordinator.shutdown()
  }

  func testRetryingAnEndedManagedSSHPaneReconnectsAndFollowsTheNewConnection() async throws {
    let (mac, _, ssh) = try await makeSSHOwner("mac")
    defer { mac.retire() }
    let before = try await observeEndedPane(of: mac, owner: ssh)
    let inventory = mac.managedSSHCopyInventory
    let (coordinator, parent, model) = try await presentHosts([], localSSH: inventory)
    defer { parent.orderOut(nil) }
    let pane = CopyPickerEndpoint.remote("ssh-copy-pane")
    // The ended pane is offered like any other, with no "unavailable" wording.
    XCTAssertNil(model.endpoints.disabledReason(for: pane, asSource: false))
    let folder = try makeCopyFolder()
    try hostBytes.write(to: folder.appendingPathComponent("file.bin"))
    model.source.navigate(folder.path)

    // Opening the pane only reports the ended connection.
    model.chooseDestination(pane)
    try await waitUntil { model.target.error != "Loading home…" }
    XCTAssertEqual(model.target.error, SSHFileUploadError.connectionEnded.uploadPickerMessage)
    let connectsAfterLooking = await ssh.connected
    XCTAssertEqual(connectsAfterLooking, 0)

    // Retry reconnects through the pane's Reconnect and follows the replacement connection.
    model.chooseDestination(pane)
    XCTAssertEqual(model.target.error, "Loading home…")
    try await selectFile(in: model, from: folder.path, to: "/ssh-home")
    XCTAssertNil(model.target.error)
    XCTAssertTrue(model.canUpload)
    XCTAssertNil(model.pairDisabledReason)
    let connects = await ssh.connected
    XCTAssertEqual(connects, 1)
    let after = try await inventory.endpoints()
    XCTAssertEqual(after.count, 1)
    XCTAssertNotEqual(after.first?.resource.generation, before.resource.generation)
    await coordinator.shutdown()
  }

  func testRetryingAfterAFailedReconnectShowsTheFailureAndKeepsRetrying() async throws {
    let (mac, _, ssh) = try await makeSSHOwner("mac")
    defer { mac.retire() }
    _ = try await observeEndedPane(of: mac, owner: ssh)
    await ssh.setMissingReconnectProfile(true)
    let (coordinator, parent, model) = try await presentHosts([], localSSH: mac.managedSSHCopyInventory)
    defer { parent.orderOut(nil) }
    let pane = CopyPickerEndpoint.remote("ssh-copy-pane")
    model.chooseDestination(pane)
    try await waitUntil { model.target.error != "Loading home…" }

    model.chooseDestination(pane)
    try await waitUntil { model.target.error != "Loading home…" && model.target.error != "Reconnecting…" }
    XCTAssertEqual(model.target.error, SSHFileUploadError.reconnectFailed.uploadPickerMessage)
    XCTAssertFalse(model.canUpload)

    await ssh.setMissingReconnectProfile(false)
    model.chooseDestination(pane)
    try await waitUntil { model.target.children["/ssh-home"] != nil }
    XCTAssertNil(model.target.error)
    await coordinator.shutdown()
  }

  func testRetryingAPaneLostToAServerRestartReconnectsDespiteItsOlderEpoch() async throws {
    let (mac, _, ssh) = try await makeSSHOwner("mac")
    defer { mac.retire() }
    mac.isDisplayed = true
    _ = mac.selectedSurface()
    await ssh.publishLostByRestart()
    try await waitUntil { mac.terminalBootstrap.canReconnectSSHPane("ssh-copy-pane") }
    let inventory = mac.managedSSHCopyInventory
    let (coordinator, parent, model) = try await presentHosts([], localSSH: inventory)
    defer { parent.orderOut(nil) }
    let pane = CopyPickerEndpoint.remote("ssh-copy-pane")
    XCTAssertNil(model.endpoints.disabledReason(for: pane, asSource: false))

    model.chooseDestination(pane)
    try await waitUntil { model.target.error != "Loading home…" }
    XCTAssertEqual(model.target.error, SSHFileUploadError.connectionEnded.uploadPickerMessage)

    model.chooseDestination(pane)
    try await waitUntil { model.target.children["/ssh-home"] != nil }
    XCTAssertNil(model.target.error)
    let connects = await ssh.connected
    XCTAssertEqual(connects, 1)
    await coordinator.shutdown()
  }

  func testAPaneTheRuntimeCannotReconnectIsStaleRatherThanRetryable() async throws {
    let (shown, _, shownSSH) = try await makeSSHOwner("mac")
    defer { shown.retire() }
    _ = try await observeEndedPane(of: shown, owner: shownSSH)
    var undecided = shown.managedSSHCopyInventory
    undecided.canReconnect = { _ in false }
    try await assertStale(undecided)

    let (hidden, _, hiddenSSH) = try await makeSSHOwner("other")
    defer { hidden.retire() }
    _ = try await observeEndedPane(of: hidden, owner: hiddenSSH)
    hidden.isDisplayed = false
    try await assertStale(hidden.managedSSHCopyInventory)
  }

  private func assertStale(_ inventory: ManagedSSHCopyInventory) async throws {
    let listed = try await inventory.endpoints()
    XCTAssertTrue(listed.isEmpty)
    do {
      _ = try await inventory.capture("ssh-copy-pane", onReconnect: {})
      XCTFail("Captured a pane that cannot reconnect")
    } catch {
      XCTAssertEqual(error as? SSHFileUploadError, .staleSession)
    }
  }

  func testBrowserOffersNoRetryWhileItsHomeIsResolving() async throws {
    var release: CheckedContinuation<String, Error>?
    let browser = UploadPickerBrowser(
      home: { _ in try await withCheckedThrowingContinuation { release = $0 } },
      list: { _, _ in .init([]) })
    XCTAssertFalse(browser.isLoadingHome)
    browser.choose(.remote("pane"))
    XCTAssertTrue(browser.isLoadingHome)
    try await waitUntil { release != nil }
    release?.resume(throwing: SSHFileUploadError.reconnectFailed)
    release = nil
    try await waitUntil { !browser.isLoadingHome }
    XCTAssertEqual(browser.error, SSHFileUploadError.reconnectFailed.uploadPickerMessage)

    browser.choose(.remote("pane"))
    XCTAssertTrue(browser.isLoadingHome)
    try await waitUntil { release != nil }
    release?.resume(returning: "/home")
    try await waitUntil { !browser.isLoadingHome }
    XCTAssertNil(browser.error)
  }

  /// A pane whose connection failed, as the owner reports it and the pane's Reconnect needs it.
  private func observeEndedPane(
    of graph: ForwardedWorkspaceGraph, owner: OwnerPaneService
  ) async throws -> ManagedSSHCopyInventory.Endpoint {
    graph.isDisplayed = true
    _ = graph.selectedSurface()
    let listed = try await graph.managedSSHCopyInventory.endpoints()
    let before = try XCTUnwrap(listed.first)
    await owner.publishSSH(state: "failed", milestones: [])
    try await waitUntil {
      graph.workspaceStore.workspaces.flatMap(\.tabStore.tabs).flatMap(\.paneContents)
        .first { $0.kind == .sshTerminal }?.sshTerminalContext?.processState == .launchFailed
    }
    return before
  }

  func testInvokingCopyOnForwardedSSHDefaultsToThatSessionAndFolder() async throws {
    let (x, _, _) = try await makeSSHOwner("x")
    defer { x.retire() }
    let coordinator = makeCoordinator()
    let parent = makeParent()
    defer { parent.orderOut(nil) }
    x.isDisplayed = true
    x.prepareUploadPicker = { request, context in
      guard let origin = x.uploadPickerOrigin(request, context: context) else { return nil }
      return {
        Task {
          await coordinator.present(
            context: context, parent: parent, origin: origin,
            servers: [x.copyPickerServer(origin: origin, isCurrent: { x.servicesAvailable })])
        }
      }
    }
    var context = x.actionContext()
    let pane = try XCTUnwrap(context.selectedPane)
    XCTAssertEqual(pane.kind, .sshTerminal)
    for trust: RemoteLocationTrust in [.requested, .reported] {
      let path = "/startup-path"
      let invokingPane = PaneActionContext(
        id: pane.id, index: pane.index, kind: .sshTerminal, title: pane.title,
        remoteCWD: path,
        resolvedTerminalContext: ResolvedTerminalContextSnapshot(
          workspaceID: try XCTUnwrap(context.workspace?.id),
          workspaceTabID: try XCTUnwrap(context.workspaceTab?.id),
          paneContentID: pane.id, paneKind: .sshTerminal, resolvedAt: Date(),
          remoteCWD: RemoteLocation(authority: "fixture.invalid", path: path, trust: trust)))
      context.selectedPane = invokingPane
      context.deliveryTargetPane = invokingPane
      guard case .succeeded = x.dispatch(ActionRequest(id: "ssh.upload_files"), context: context)
      else { return XCTFail("Copy action unavailable from SSH pane") }
      try await waitUntil {
        guard let target = coordinator.model?.target else { return false }
        return target.children[target.folder] != nil
      }
      let model = try XCTUnwrap(coordinator.model)
      XCTAssertEqual(model.target.endpoint, .ssh(.server("x"), pane.id))
      XCTAssertEqual(model.target.folder, trust == .reported ? path : "/ssh-home")
      XCTAssertEqual(model.source.endpoint, .local)
      await coordinator.shutdown()
      try await waitUntil { coordinator.panel == nil }
    }
    let request = ActionRequest(id: "ssh.upload_files", payload: [
      "pane_id": .string(pane.id.rawValue),
      "profile_id": .string(OwnerPaneService.profileID.uuidString),
      "destination": .string("/chosen"),
    ])
    XCTAssertEqual(x.uploadPickerOrigin(request, context: context)?.folder, "/chosen")
    x.prepareUploadPicker = { _, _ in nil }
  }

  func testParentClosedDuringInventoryDoesNotRetainSheet() async throws {
    let (x, fixture, _) = try await makeSSHOwner("x")
    defer { x.retire() }
    let parent = makeParent()
    let coordinator = makeCoordinator()
    coordinator.beginSheetForTesting = nil
    coordinator.endSheetForTesting = nil
    let origin = UploadPickerOrigin(owner: .local, pane: nil)
    let server = x.copyPickerServer(origin: origin, isCurrent: { x.servicesAvailable })
    await fixture.holdInventory()
    var focusFinishes = 0
    let opening = Task {
      await coordinator.present(
        context: ActionContextSnapshot(), parent: parent, origin: origin, servers: [server],
        finishFocus: { focusFinishes += 1 })
    }
    try await fixture.waitForPausedListing()
    parent.close()
    XCTAssertFalse(parent.isVisible)
    await fixture.releaseListing()
    await opening.value
    XCTAssertNil(parent.attachedSheet)
    XCTAssertNil(coordinator.panel)
    XCTAssertNil(coordinator.model)
    XCTAssertEqual(focusFinishes, 1)

    let newParent = makeParent()
    defer { newParent.orderOut(nil) }
    await coordinator.present(context: ActionContextSnapshot(), parent: newParent, origin: origin)
    XCTAssertNotNil(newParent.attachedSheet)
    XCTAssertNotNil(coordinator.model)
    await coordinator.shutdown()
  }

  private func makeSSHOwner(_ id: String, bytes: Data? = nil, changeDuringCopy: Bool = false)
    async throws -> (ForwardedWorkspaceGraph, ForwardedPickerService, OwnerPaneService)
  {
    let identity = ServerIdentity(serverID: id, epoch: "one")
    let pane: PaneContentID = "ssh-copy-pane"
    let tab: WorkspaceTabID = "ssh-copy-tab"
    let profile = try SSHProfile(
      id: OwnerPaneService.profileID, profileRevision: 1, displayName: "SSH on " + id,
      address: "fixture.invalid", createdAt: Date(), updatedAt: Date())
    let context = SSHTerminalPaneContext(
      launchIdentity: try SSHPaneLaunchIdentity(profile: profile),
      serverResource: OwnerPaneService.persistedResource(owner: identity))
    let rows = try SessionRestoreFixture.rows(
      workspaceRows: [SessionRestoreFixture.workspaceRow(id: .init("base"), isDefault: true)],
      tabs: [SessionRestoreFixture.tabPayload(id: tab, focusedPaneID: pane)],
      tabWorkspaceIDs: [.init("base")],
      panes: [SessionRestoreFixture.panePayload(
        id: pane, tabID: tab, kind: .sshTerminal, terminalContext: nil, sshTerminalContext: context)],
      layouts: [SessionRestoreFixture.layoutPayload(tabID: tab, paneIDs: [pane], slotIDs: ["ssh"])])
    let ssh = OwnerPaneService(rows: rows, epoch: identity.epoch, readyHelper: true, serverID: id,
      copyBytes: bytes, changeDuringCopy: changeDuringCopy)
    let host = ForwardedPickerService(id: id, rows: rows, host: true, ssh: ssh)
    let graph = try await makeFixtureGraph(host)
    graph.standInSSHServer(ssh)
    return (graph, host, ssh)
  }

  private var hostBytes: Data { Data((0..<40_000).map { UInt8(truncatingIfNeeded: $0) }) }

  private func makeCopyFolder() throws -> URL {
    let folder = URL.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  private func presentHosts(
    _ graphs: [ForwardedWorkspaceGraph], localSSH: ManagedSSHCopyInventory? = nil
  ) async throws
    -> (UploadPickerCoordinator, NSWindow, UploadPickerModel)
  {
    let coordinator = makeCoordinator()
    let parent = makeParent()
    let origin = UploadPickerOrigin(owner: .local, pane: nil, folder: "/")
    let servers = graphs.map { graph in
      graph.copyPickerServer(origin: origin, isCurrent: { graph.servicesAvailable })
    }
    XCTAssertTrue(servers.allSatisfy { $0.terminal == nil })
    await coordinator.present(
      context: ActionContextSnapshot(), parent: parent, origin: origin, servers: servers,
      localSSH: localSSH)
    let model = try XCTUnwrap(coordinator.model)
    try await waitUntil { model.target.children["/"] != nil }
    return (coordinator, parent, model)
  }

  private func selectFile(in model: UploadPickerModel, from source: String, to target: String) async throws {
    try await waitUntil {
      !model.resetting && model.source.children[source] != nil && model.target.children[target] != nil
    }
    let entry = try XCTUnwrap(model.source.children[source]?.first { !$0.isDirectory })
    model.select(entry, visible: [entry], command: false, shift: false)
    XCTAssertTrue(model.canUpload, model.pairDisabledReason ?? "")
  }

  private func copyFile(in model: UploadPickerModel, from source: String, to target: String) async throws {
    try await selectFile(in: model, from: source, to: target)
    model.upload()
    try await waitUntil { !model.running }
  }

  private func makeHost(
    _ id: String, bytes: Data? = nil, holdSecondChunk: Bool = false, supportsHostUpload: Bool = true
  ) async throws -> (ForwardedWorkspaceGraph, ForwardedPickerService) {
    let rows = try SessionRestoreFixture.bootstrappedRows()
    let fixture = ForwardedPickerService(
      id: id, rows: rows, host: supportsHostUpload, bytes: bytes,
      holdSecondChunk: holdSecondChunk)
    return (try await makeFixtureGraph(fixture), fixture)
  }

  private func makeFixtureGraph(_ fixture: ForwardedPickerService) async throws -> ForwardedWorkspaceGraph {
    let client = ServerServiceClient(transport: fixture)
    let handshake = try await client.handshake()
    let loaded = try await ServerSessionService.loadForwarded(
      client: client, handshake: handshake, expectedEpoch: fixture.identity.epoch)
    return try ForwardedWorkspaceGraph(
      handshake: handshake, service: loaded.service, layout: loaded.layout.value,
      viewStateRoot: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString),
      configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: HeadlessTerminalRuntimeAdapter(),
      onWriteFailure: { XCTFail("\($0)") }, onReconnect: {})
  }

  private func startCopy(in model: UploadPickerModel) async throws -> Data {
    let folder = try makeCopyFolder()
    let bytes = Data(repeating: 0xff, count: 40_000)
    let input = folder.appendingPathComponent("from-book.txt")
    try bytes.write(to: input)
    // Retain the file across retry.
    addTeardownBlock { try FileManager.default.removeItem(at: input) }
    model.source.navigate(folder.path)
    try await waitUntil { model.source.children[folder.path] != nil }
    let entry = try XCTUnwrap(model.source.children[folder.path]?.first)
    model.select(entry, visible: [entry], command: false, shift: false)
    XCTAssertTrue(model.canUpload)
    model.upload()
    try await waitUntil { !model.running }
    XCTAssertEqual(model.results.first?.error, .writeFailed)
    return bytes
  }

  private func waitUntil(_ predicate: () -> Bool) async throws {
    for _ in 0..<300 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(predicate(), "Timed out waiting for picker state")
  }

  private func makeServer(_ id: String) async throws
    -> (ForwardedWorkspaceGraph, ForwardedPickerService, PaneContentID)
  {
    let fixture = ForwardedPickerService(id: id, rows: try SessionRestoreFixture.validTwoTabRows())
    let client = ServerServiceClient(transport: fixture)
    let handshake = try await client.handshake()
    let loaded = try await ServerSessionService.loadForwarded(
      client: client, handshake: handshake, expectedEpoch: fixture.identity.epoch)
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(.init(
        socketPath: "/dev/null", pinnedServerID: fixture.identity.serverID,
        expectedEpoch: fixture.identity.epoch)),
      makeServerStatusView: { _, _, _ in NSView() })
    let graph = try ForwardedWorkspaceGraph(
      handshake: handshake, service: loaded.service, layout: loaded.layout.value,
      viewStateRoot: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString),
      configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: adapter, onWriteFailure: { XCTFail("\($0)") }, onReconnect: {})
    let pane = try XCTUnwrap(graph.actionContext().selectedPane?.id)
    let session = try XCTUnwrap(adapter.handles[pane]?.localServerSession)
    session.receive(Data(#"{"type":"snapshot","data":"","pid":123}"#.utf8))
    return (graph, fixture, pane)
  }
}

private actor ForwardedPickerService: ServerServiceTransport {
  nonisolated let identity: ServerIdentity
  private let layout: SessionPersistenceTransport
  private let operation = UUID().uuidString
  private let host: Bool
  private let ssh: OwnerPaneService?
  private let bytes: Data?
  private let holdSecondChunk: Bool
  private let revision = String(repeating: "a", count: 64)
  private var pausedRead: CheckedContinuation<Bool, Never>?
  private(set) var readPaths: [String] = []
  private var input = Data()
  private var size = 0
  private var lostAppend = false
  private var published = false
  private var pausedListing: CheckedContinuation<Void, Never>?
  private var inventoryHeld = false
  private(set) var calls: [String] = []
  private(set) var destinations: [String] = []
  private(set) var completed = Data()
  private(set) var terminals: [String] = []

  init(
    id: String, rows: SessionRowSnapshot, host: Bool = false, bytes: Data? = nil,
    holdSecondChunk: Bool = false, ssh: OwnerPaneService? = nil
  ) {
    self.host = host
    self.ssh = ssh
    self.bytes = bytes
    self.holdSecondChunk = holdSecondChunk
    let identity = ServerIdentity(serverID: id, epoch: "one")
    self.identity = identity
    layout = SessionPersistenceTransport(
      replies: [.layout("initial", ServerSessionSnapshot(rows: rows))], identity: identity)
  }

  func holdInventory() { inventoryHeld = true }

  func waitForPausedListing() async throws {
    for _ in 0..<300 {
      if pausedListing != nil { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    _ = try XCTUnwrap(pausedListing)
  }

  func releaseListing() {
    pausedListing?.resume()
    pausedListing = nil
  }

  func waitForPausedRead() async throws {
    for _ in 0..<300 {
      if pausedRead != nil { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    _ = try XCTUnwrap(pausedRead)
  }

  func releaseRead(changed: Bool) {
    pausedRead?.resume(returning: changed)
    pausedRead = nil
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try XCTUnwrap(envelope["service"] as? [String: Any])
    let method = try XCTUnwrap(call["method"] as? String)
    if method == "server.info" {
      return try serviceResponse(call, owner: identity, result: serverInfo())
    }
    if method.hasPrefix("ssh."), let ssh {
      if inventoryHeld && method == "ssh.connections.list" {
        inventoryHeld = false
        await withCheckedContinuation { pausedListing = $0 }
      }
      return try await ssh.exchange(request, timeout: timeout)
    }
    if method.hasPrefix("session.") {
      return try await layout.exchange(request, timeout: timeout)
    }
    let owner = try XCTUnwrap(call["identity"] as? [String: String])
    let arguments = try XCTUnwrap(call["payload"] as? [String: Any])
    XCTAssertEqual(owner, ["serverID": identity.serverID, "epoch": identity.epoch])
    calls.append(method)
    var response: [String: Any] = [
      "version": 1, "id": try XCTUnwrap(call["id"]),
      "identity": owner, "revision": 0,
    ]
    switch method {
    case "files.upload.destination":
      terminals.append(try XCTUnwrap(arguments["terminalID"] as? String))
      response["result"] = ["home": "/owner", "directory": "/owner/launch", "source": "launch"]
    case "files.list":
      let paginated = arguments["path"] as? String == "/paused"
      if paginated {
        await withCheckedContinuation { pausedListing = $0 }
      }
      var entries: [[String: Any]] = [["name": identity.serverID + "-child", "kind": "directory", "size": 0]]
      if let bytes {
        entries.append(["name": "from-book.txt", "kind": "file", "size": bytes.count])
      }
      response["result"] = [
        "entries": entries,
        "limited": false, "token": paginated ? "fixture-page-token" : "",
        "pages": paginated ? 2 : 0,
      ]
    case "files.page":
      XCTAssertEqual(arguments["token"] as? String, "fixture-page-token")
      response["result"] = [["name": "page-child", "kind": "directory", "size": 0]]
    case "files.read":
      try await read(arguments, into: &response)
    case _ where method.hasPrefix("files.upload."):
      try upload(method, arguments, into: &response)
    default:
      throw ServerServiceError.unsupported
    }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": response])
  }

  private func serverInfo() -> [String: Any] {
    var info = OwnerPaneService.info()
    info["hostname"] = identity.serverID
    var methods = ServerSessionService.methods.union([ServerSessionStream.method])
      .union(UploadPickerServer.browseMethods)
      .union(HostFileUpload.methods).union(["files.upload.destination"])
    if ssh != nil {
      methods.formUnion(OwnerPaneService.info()["methods"] as? [String] ?? [])
      methods.formUnion([
        "ssh.upload.status", "ssh.upload.append", "ssh.upload.commit",
        "ssh.upload.cancel", "ssh.upload.release",
      ])
    }
    if host { methods.formUnion(HostFileUpload.hostMethods.union(["files.read"])) }
    info["methods"] = Array(methods)
    return info
  }

  private func read(_ arguments: [String: Any], into response: inout [String: Any]) async throws {
    let bytes = try XCTUnwrap(bytes)
    let path = try XCTUnwrap(arguments["path"] as? String)
    XCTAssertEqual(path, "/owner/from-book.txt")
    readPaths.append(path)
    let offset = try XCTUnwrap(arguments["offset"] as? Int)
    let limit = try XCTUnwrap(arguments["max_bytes"] as? Int)
    if readPaths.count > 1 { XCTAssertEqual(arguments["expected_revision"] as? String, revision) }
    let changed = holdSecondChunk && offset > 0
      ? await withCheckedContinuation { pausedRead = $0 } : false
    if changed {
      response["error"] = ["code": "file_changed", "message": "fixture changed"]
    } else {
      let end = min(bytes.count, offset + limit)
      response["result"] = [
        "kind": "file", "size": bytes.count, "offset": offset, "revision": revision,
        "data": bytes.subdata(in: offset..<end).base64EncodedString(), "hasMore": end < bytes.count,
      ]
    }
  }

  private func receipt(_ state: String = "staging") -> [String: Any] {
    ["id": operation, "state": state, "size": size, "received": input.count]
  }

  private func upload(
    _ method: String, _ arguments: [String: Any], into response: inout [String: Any]
  ) throws {
    switch method {
    case "files.upload.begin", "files.upload.beginHost":
      if host {
        XCTAssertEqual(method, "files.upload.beginHost")
        XCTAssertNil(arguments["terminalID"])
      } else {
        terminals.append(try XCTUnwrap(arguments["terminalID"] as? String))
      }
      XCTAssertEqual(arguments["name"] as? String, "from-book.txt")
      destinations.append(try XCTUnwrap(arguments["directory"] as? String))
      input = Data()
      size = try XCTUnwrap(arguments["size"] as? Int)
      var accepted = receipt()
      if host { accepted["destinationIdentity"] = ["device": 1, "inode": 2] }
      response["result"] = accepted
    case "files.upload.append":
      XCTAssertEqual(arguments["offset"] as? Int, input.count)
      input.append(try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(arguments["data"] as? String))))
      if !host && !lostAppend {
        lostAppend = true
        throw ServerServiceError.disconnected
      }
      response["result"] = receipt()
    case "files.upload.commit":
      if !host && destinations.count == 1 {
        response["error"] = ["code": "write_failed", "message": "fixture failure"]
      } else {
        published = true
        completed = input
        if !host { throw ServerServiceError.disconnected }
        let basename = bytes == nil ? "from-book.txt" : "from-book (1).txt"
        let path = try XCTUnwrap(destinations.last) + "/" + basename
        response["result"] = receipt("published").merging(["path": path]) { _, path in path }
      }
    case "files.upload.status":
      var value = receipt(published ? "published" : "staging")
      if published { value["path"] = "/owner/launch/from-book.txt" }
      response["result"] = value
    case "files.upload.release":
      response["result"] = receipt()
    default:
      throw ServerServiceError.unsupported
    }
  }
}
