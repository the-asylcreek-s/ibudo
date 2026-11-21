import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoServices
import XCTest

extension LocalControlEndpointTests {
  func testGitStatusReadsTheAddressedNonRepositoryTab() async throws {
    let fixture = LocalControlEndpointFixture()
    let tabStore = try XCTUnwrap(fixture.workspaceStore.selectedWorkspace?.tabStore)
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-git-status-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    XCTAssertTrue(tabStore.recordTerminalReportedCWD(directory.path, for: "pane-one-a-1"))

    let response = try await fixture.responseAsync(
      from: fixture.endpoint(),
      request: Self.request(
        address: ["workspace": "workspace:base", "workspace_tab": "tab:tab-one-a"],
        intent: ["kind": "git.status"]))
    XCTAssertTrue(response.ok)
    XCTAssertEqual(response.target?["workspace_tab"], "tab:tab-one-a")
    XCTAssertEqual(response.data?["available"], .bool(false))
    XCTAssertEqual(response.data?["reason"], .string("not_a_repository"))
  }

  func testGitStatusReadsRealRepositoryThroughAddressedTab() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let tracked = repo.appendingPathComponent("tracked.txt")
    try Data("original".utf8).write(to: tracked)
    try runGit(["add", "tracked.txt"], in: repo)
    try runGit(
      ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
       "-c", "core.hooksPath=/dev/null", "commit", "--no-gpg-sign", "-m", "initial"], in: repo)
    try Data("staged".utf8).write(to: tracked)
    try runGit(["add", "tracked.txt"], in: repo)
    try Data("tracked.txt filter=fixture\n".utf8)
      .write(to: repo.appendingPathComponent(".git/info/attributes"))
    try runGit(["config", "filter.fixture.clean", "/usr/bin/tee .clean-marker"], in: repo)
    try runGit(["config", "filter.fixture.required", "true"], in: repo)
    let marker = repo.appendingPathComponent(".clean-marker")
    try Data("unstaged".utf8).write(to: tracked)
    try Data("new".utf8).write(to: repo.appendingPathComponent("new.txt"))

    let fixture = LocalControlEndpointFixture()
    let tabStore = try XCTUnwrap(fixture.workspaceStore.selectedWorkspace?.tabStore)
    XCTAssertTrue(tabStore.recordTerminalReportedCWD(repo.path, for: "pane-one-b-1"))
    let repositoryStore = GitRepositoryStore()
    let operations = GitOperationQueue(repositoryStore: repositoryStore)
    let gitStore = GitFocusedRepoRuntimeStore(
      repositoryRefreshService: GitRepositoryRefreshService(repositoryStore: repositoryStore),
      repositoryMutationService: GitRepositoryMutationService(operationQueue: operations),
      traceRecorder: nil)
    gitStore.executionRuntime = GitRepositoryExecutionRuntime(
      repositoryStore: repositoryStore, operationQueue: operations,
      captureRemote: { _ in
        XCTFail("Local Git status attempted SSH")
        throw GitRemoteTransportError.unavailable
      })
    let endpoint = fixture.endpoint()
    endpoint.reads.gitStore = gitStore
    let request = Self.request(
      address: ["workspace": "workspace:base", "workspace_tab": "tab:tab-one-b"],
      intent: ["kind": "git.status"])
    let status = try await fixture.responseAsync(from: endpoint, request: request)
    XCTAssertEqual(status.data?["available"], .bool(true), "Git status response: \(String(describing: status.data))")
    XCTAssertTrue(status.ok)
    XCTAssertEqual(status.target?["workspace_tab"], "tab:tab-one-b")
    XCTAssertEqual(status.data?["repository_id"], .string(canonicalPath(repo)))
    XCTAssertEqual(status.data?["detached"], .bool(false))
    XCTAssertEqual(status.data?["truncated"], .bool(false))
    let trackedChange: LocalControlJSONValue = .array([
      .object(["path": .string("tracked.txt"), "status": .string("modified")])
    ])
    XCTAssertEqual(status.data?["staged"], trackedChange)
    XCTAssertEqual(status.data?["unstaged"], trackedChange)
    XCTAssertEqual(status.data?["untracked"], .array([
      .object(["path": .string("new.txt"), "status": .string("untracked")])
    ]))

    XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    try runGit(["config", "--remove-section", "filter.fixture"], in: repo)
    try runGit(["-c", "core.hooksPath=/dev/null", "checkout", "--detach", "HEAD"], in: repo)
    let detached = try await fixture.responseAsync(from: endpoint, request: request)
    XCTAssertTrue(detached.ok)
    XCTAssertEqual(detached.data?["detached"], .bool(true))
    XCTAssertEqual(detached.data?["branch"], .null)
    XCTAssertEqual(detached.data?["upstream"], .null)
    XCTAssertEqual(detached.data?["ahead"], .number(0))
    XCTAssertEqual(detached.data?["behind"], .number(0))

    let remote = fixture.endpoint(contextPreflight: { context in
      var remoteContext = context
      remoteContext.lastTerminalLikePane = TerminalLikeActionContext(
        id: "pane-one-b-1", localCWD: repo.path, remoteCWD: "/remote/repo")
      return remoteContext
    })
    remote.reads.gitStore = gitStore
    let unavailable = try await fixture.responseAsync(from: remote, request: request)
    XCTAssertTrue(unavailable.ok)
    XCTAssertEqual(unavailable.data?["available"], .bool(false))
    XCTAssertEqual(unavailable.data?["reason"], .string("remote_git_unavailable"))
  }

  func testSearchReplayPreservesPaneAndRejectsStaleFocus() async throws {
    let fixture = LocalControlEndpointFixture()
    let tabStore = try XCTUnwrap(fixture.workspaceStore.selectedWorkspace?.tabStore)
    guard case .created(let otherPane) = tabStore.createLocalTerminalPane(in: "tab-one-a") else {
      return XCTFail("Expected a second pane")
    }
    tabStore.focusPaneContent("pane-one-a-1", in: "tab-one-a")
    let registry = try ActionRegistry(descriptors: [
      LocalControlEndpointFixture.descriptor(id: "pane.split_right", fields: [:])
    ])
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: registry),
      runAction: { request, _, _ in
        XCTFail("A stale replay must not run")
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      })
    endpoint.reads.search = { _, _, _ in
      [
        RootSearchRow(
          id: "action:pane.split_right", kind: .action, title: "Split Right", subtitle: nil,
          category: "Pane", typeLabel: "Command", actionID: "pane.split_right",
          shortcutLabel: nil,
          primaryAction: RootSearchAction(title: "Split Right", actionID: "pane.split_right", enabled: true),
          secondaryActions: [])
      ]
    }
    let search = try await fixture.responseAsync(
      from: endpoint,
      request: Self.request(
        address: ["workspace_tab": "tab:active"],
        intent: ["kind": "search.query", "payload": ["query": "split right"]]))
    XCTAssertTrue(search.ok)
    var replay = try XCTUnwrap(
      search.data?["results"]?.arrayValue?.first?.objectValue?["request"]?.objectValue)
    let address = try XCTUnwrap(replay.removeValue(forKey: "address")?.objectValue)
    XCTAssertEqual(address["workspace"], .string("workspace:base"))
    XCTAssertEqual(address["workspace_tab"], .string("tab:tab-one-a"))
    XCTAssertEqual(address["pane"], .string("pane:pane-one-a-1"))
    XCTAssertEqual(address["app_boot_id"], .string(fixture.identity.appBootID))
    XCTAssertEqual(address["context_generation"], .number(Double(fixture.identity.contextGeneration)))

    tabStore.focusPaneContent(otherPane, in: "tab-one-a")
    XCTAssertEqual(tabStore.selectedTab?.focusState.selectedPaneContentID, otherPane)
    fixture.identity.recordContextMutation(from: fixture.workspaceStore)

    let encoder = JSONEncoder()
    let replayAddress = try XCTUnwrap(
      JSONSerialization.jsonObject(with: encoder.encode(address)) as? [String: Any])
    let replayIntent = try XCTUnwrap(
      JSONSerialization.jsonObject(with: encoder.encode(replay)) as? [String: Any])
    let response = try await fixture.responseAsync(
      from: endpoint, request: Self.request(address: replayAddress, intent: replayIntent))
    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.code, .staleRequest)
    XCTAssertEqual(response.error?.diagnosticCode, "context_generation_mismatch")
  }

  func testEndpointOwnedIntentsReturnContractFields() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()

    let ping = try fixture.response(
      from: endpoint,
      request: Self.request(intent: ["kind": "app.ping"], requestID: "ping-contract")
    )
    XCTAssertTrue(ping.ok)
    XCTAssertEqual(ping.body?["protocol"], .string(LocalControlProtocol.name))
    XCTAssertEqual(ping.body?["schema_version"], .number(1))
    XCTAssertEqual(ping.body?["app_boot_id"], .string("boot-1"))
    XCTAssertEqual(ping.body?["instance_id"], .string("instance-1"))
    XCTAssertEqual(ping.body?["ready"], .bool(true))

    let identify = try fixture.response(
      from: endpoint,
      request: Self.request(intent: ["kind": "app.identify"], requestID: "identify-contract")
    )
    XCTAssertTrue(identify.ok)
    XCTAssertEqual(identify.body?["bundle_id"], .string("com.ibudo.tests"))
    XCTAssertEqual(
      identify.body?["selected_workspace"]?.objectValue?["handle"], .string("workspace:base"))
    XCTAssertEqual(identify.body?["selected_tab"]?.objectValue?["handle"], .string("tab:tab-one-a"))
    XCTAssertEqual(
      identify.body?["selected_pane"]?.objectValue?["handle"], .string("pane:pane-one-a-1"))
    XCTAssertEqual(
      identify.body?["delivery_target_pane"]?.objectValue?["handle"],
      .string("pane:pane-one-a-1"))
    XCTAssertEqual(identify.body?["keyboard_owner_pane"], .null)
    XCTAssertEqual(identify.body?["focused_pane"], .null)
    XCTAssertTrue(
      identify.body?["capabilities"]?.arrayValue?.contains(.string("action.run")) == true)
    XCTAssertTrue(
      identify.body?["capabilities"]?.arrayValue?.contains(.string("action.availability"))
        == true)
    XCTAssertFalse(
      identify.body?["capabilities"]?.arrayValue?.contains(.string("pane.focus")) == true)

    let capabilities = try fixture.response(
      from: endpoint,
      request: Self.request(intent: ["kind": "app.capabilities"], requestID: "cap-contract")
    )
    XCTAssertTrue(capabilities.ok)
    XCTAssertEqual(capabilities.body?["schema_version"], .number(1))
    XCTAssertTrue(
      capabilities.body?["endpoint_intents"]?.arrayValue?.contains(.string("context.current"))
        == true)
    XCTAssertTrue(
      capabilities.body?["endpoint_intents"]?.arrayValue?.contains(.string("action.run")) == true)
    XCTAssertTrue(
      capabilities.body?["endpoint_intents"]?.arrayValue?.contains(.string("action.availability"))
        == true)
    XCTAssertTrue(
      capabilities.body?["action_ids"]?.arrayValue?.contains(.string("pane.focus")) == true)
    for actionID in [
      "pane.focus_left",
      "pane.focus_right",
      "pane.focus_up",
      "pane.focus_down",
    ] {
      XCTAssertTrue(
        capabilities.body?["action_ids"]?.arrayValue?.contains(.string(actionID)) == true)
    }
    XCTAssertFalse(
      capabilities.body?["action_ids"]?.arrayValue?.contains(.string("action.run")) == true)
  }

  func testActionCatalogNeedsNoTargetAndUsesSourcePolicy() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: try ActionRegistry.builtIns())
    )
    let response = try fixture.response(
      from: endpoint,
      request: Self.request(intent: ["kind": "actions.list"], requestID: "catalog")
    )

    XCTAssertTrue(response.ok)
    XCTAssertNil(response.target)
    XCTAssertEqual(response.requestID, "catalog")
    let entries = try XCTUnwrap(response.body?["actions"]?.arrayValue)
    XCTAssertTrue(entries.contains { $0.objectValue?["id"] == .string("workspace.select") })

    let rejected = try fixture.response(
      from: endpoint,
      request: Self.request(
        source: ["kind": "helper", "tool": "untrusted/tool"],
        intent: ["kind": "actions.list"]
      )
    )
    XCTAssertEqual(rejected.error?.code, .unauthorizedSource)
  }

  func testEndpointOwnedPaneAddressRequiresFreshness() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    for kind in ["app.ping", "app.identify", "app.capabilities"] {
      var staleAddress = fixture.validPaneAddress()
      staleAddress["context_generation"] = fixture.identity.contextGeneration + 1

      let response = try fixture.response(
        from: endpoint,
        request: Self.request(
          address: staleAddress,
          intent: ["kind": kind],
          requestID: "\(kind)-stale-pane"
        )
      )

      XCTAssertFalse(response.ok)
      XCTAssertEqual(response.error?.code, .staleRequest)
      XCTAssertEqual(response.error?.diagnosticCode, "context_generation_mismatch")
    }
  }

  func testEndpointRejectsInvalidMalformedProtocolAndSourceBeforeResolution() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()

    let invalidJSON = try fixture.responseData(from: endpoint, data: Data("{".utf8))
    XCTAssertEqual(invalidJSON.error?.code, .invalidJSON)

    let malformed = try fixture.response(
      from: endpoint,
      request: [
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "bad",
        "source": ["kind": "helper", "tool": "tests"],
      ]
    )
    XCTAssertEqual(malformed.error?.code, .invalidRequest)
    XCTAssertEqual(malformed.requestID, "bad")

    let unsupportedProtocol = try fixture.response(
      from: endpoint,
      request: Self.request(
        protocolName: "other",
        intent: ["kind": "app.ping"],
        requestID: "bad-protocol"
      )
    )
    XCTAssertEqual(unsupportedProtocol.error?.code, .unsupportedProtocol)
    XCTAssertEqual(unsupportedProtocol.requestID, "bad-protocol")

    let missingSource = try fixture.response(
      from: endpoint,
      request: [
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "missing-source",
        "intent": ["kind": "app.ping"],
      ]
    )
    XCTAssertEqual(missingSource.error?.code, .unauthorizedSource)
    XCTAssertEqual(missingSource.requestID, "missing-source")

    let malformedSource = try fixture.response(
      from: endpoint,
      request: Self.request(source: ["kind": "helper", "tool": ""], intent: ["kind": "app.ping"])
    )
    XCTAssertEqual(malformedSource.error?.code, .unauthorizedSource)
    XCTAssertEqual(malformedSource.error?.diagnosticCode, "malformed_source")

    let unsupportedSource = try fixture.response(
      from: endpoint,
      request: Self.request(
        source: ["kind": "daemon", "tool": "tests"], intent: ["kind": "app.ping"])
    )
    XCTAssertEqual(unsupportedSource.error?.code, .unsupportedSource)

    let untrustedTool = try fixture.response(
      from: endpoint,
      request: Self.request(
        source: ["kind": "helper", "tool": "bad tool"], intent: ["kind": "app.ping"])
    )
    XCTAssertEqual(untrustedTool.error?.code, .unauthorizedSource)

    let unsupportedTool = try fixture.response(
      from: fixture.endpoint(
        sourcePolicy: LocalControlSourcePolicy(unsupportedTools: ["old-helper"])),
      request: Self.request(
        source: ["kind": "helper", "tool": "old-helper"], intent: ["kind": "app.ping"])
    )
    XCTAssertEqual(unsupportedTool.error?.code, .unsupportedSource)
  }

  func testActionAvailabilityDoesNotRunHandlerAndRunDispatchesWithoutUsage() throws {
    let fixture = LocalControlEndpointFixture()
    let handlerCalls = LocalControlEndpointCounter()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry(descriptors: [
        LocalControlEndpointFixture.descriptor(
          id: "pane.focus",
          fields: [
            "workspace_tab_id": ActionPayloadField(.string),
            "pane_id": ActionPayloadField(.string),
          ],
          handler: { request, _, _ in
            handlerCalls.increment()
            return .succeeded(ActionDispatchReceipt(actionID: request.id))
          })
      ]))
    let endpoint = fixture.endpoint(dispatcher: dispatcher)
    let address = fixture.validPaneAddress()

    let availability = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: address,
        intent: ["kind": "action.availability", "action_id": "pane.focus"],
        requestID: "availability"
      )
    )
    XCTAssertTrue(availability.ok)
    XCTAssertEqual(handlerCalls.value, 0)

    let run = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: address,
        intent: ["kind": "action.run", "action_id": "pane.focus"],
        requestID: "run"
      )
    )
    XCTAssertTrue(run.ok)
    XCTAssertEqual(handlerCalls.value, 1)
  }

  func testActionRunDispatchesWithLocalControlSourceTrace() throws {
    let fixture = LocalControlEndpointFixture()
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let dispatcher = ActionDispatcher(registry: LocalControlEndpointFixture.registry())
    var observedPostDispatches: [ActionRequest] = []
    let commandRoutingRuntime = CommandRoutingLaunchBootstrap.runtime(
      configuration: nil,
      registry: LocalControlEndpointFixture.registry(),
      dispatcher: dispatcher
    )
    let endpoint = fixture.endpoint(
      dispatcher: dispatcher,
      runAction: { request, context, confirmation in
        XCTAssertEqual(confirmation, .none)
        return CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
          request,
          context: context,
          runtime: commandRoutingRuntime,
          source: "local_control",
          tracing: ActionDispatchTraceContext(
            runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue)
          ),
          confirmAction: { _, _, _ in false },
          postDispatchObserver: { request, _ in observedPostDispatches.append(request) }
        )
      }
    )

    let response = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: fixture.validPaneAddress(),
        intent: ["kind": "action.run", "action_id": "pane.focus"],
        requestID: "source-trace"
      )
    )

    XCTAssertTrue(response.ok)
    let dispatchTrace = try XCTUnwrap(
      lines.lines.first { $0.contains("\"name\":\"action.dispatch\"") })
    XCTAssertTrue(dispatchTrace.contains("\"action.source\":\"local_control\""))
    XCTAssertEqual(observedPostDispatches.map(\.id), ["pane.focus"])
  }

  func testConfirmationRequiredReturnsSingleUseChallenge() throws {
    let fixture = LocalControlEndpointFixture()
    let handlerCalls = LocalControlEndpointCounter()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry(descriptors: [
        LocalControlEndpointFixture.descriptor(
          id: "workspace_tab.close",
          fields: ["workspace_tab_id": ActionPayloadField(.string)],
          requiresConfirmation: true,
          handler: { _, _, _ in
            handlerCalls.increment()
            return .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close"))
          }
        )
      ]))
    let endpoint = fixture.endpoint(dispatcher: dispatcher)
    let address = fixture.validTabAddress()
    var intent = ["kind": "action.run", "action_id": "workspace_tab.close"]
    let response = try fixture.response(
      from: endpoint, request: Self.request(address: address, intent: intent))

    XCTAssertTrue(response.ok)
    XCTAssertEqual(response.data?["status"], .string("confirmation_required"))
    XCTAssertEqual(handlerCalls.value, 0)
    guard case .string(let token) = response.data?["confirmation_token"] else {
      return XCTFail("Missing confirmation token")
    }

    intent["confirmation_token"] = token
    let retry = Self.request(address: address, intent: intent)
    XCTAssertTrue(try fixture.response(from: endpoint, request: retry).ok)
    XCTAssertEqual(handlerCalls.value, 1)
    let replay = try fixture.response(from: endpoint, request: retry)
    XCTAssertEqual(replay.error?.code, .invalidConfirmation)
    XCTAssertEqual(replay.error?.diagnosticCode, "confirmation_token_unknown_or_used")
    XCTAssertEqual(handlerCalls.value, 1)
  }

  func testBackgroundRequestRejectsSynchronousAction() async throws {
    let fixture = LocalControlEndpointFixture()
    let handlerCalls = LocalControlEndpointCounter()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry(descriptors: [
        LocalControlEndpointFixture.descriptor(id: "pane.focus", fields: [:]) { request, _, _ in
          handlerCalls.increment()
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
      ]))
    let response = try await fixture.responseAsync(
      from: fixture.endpoint(dispatcher: dispatcher),
      request: Self.request(
        address: fixture.validPaneAddress(),
        intent: ["kind": "action.run", "action_id": "pane.focus", "background": true]))
    XCTAssertEqual(response.error?.code, .invalidRequest)
    XCTAssertEqual(response.error?.diagnosticCode, "background_requires_async_dispatch")
    XCTAssertEqual(handlerCalls.value, 0)
  }

  func testWorkspaceDeletePollsRuntimeConfirmationAndReceipt() async throws {
    let fixture = try WorkspaceDeleteFixture()
    let catalog = try LocalControlEndpointFixture().response(
      from: fixture.endpoint, request: Self.request(intent: ["kind": "actions.list"]))
    let delete = try XCTUnwrap(
      catalog.data?["actions"]?.arrayValue?.first {
        $0.objectValue?["id"] == .string("workspace.delete")
      }?.objectValue)
    XCTAssertEqual(delete["requires_confirmation"], .bool(true))
    let runtimeToken = try await fixture.continuation(tabID: fixture.firstTabID)

    fixture.adapter.closeResults[fixture.paneID] = .closed(fixture.paneID)
    let result = try await fixture.confirm(runtimeToken, tabID: fixture.firstTabID)
    XCTAssertEqual(result.data?["status"], .string("succeeded"))
    XCTAssertEqual(
      result.data?["result"]?.objectValue?["receipt"]?.objectValue?["action_id"],
      .string("workspace.delete"))
    XCTAssertEqual(
      fixture.adapter.closeRequests.map(\.reason),
      [.userRequested, .userConfirmed(fixture.prompt.id)])
    XCTAssertFalse(
      fixture.runtime.workspaceStore.workspaces.contains { $0.id == fixture.workspaceID })
  }

  func testWorkspaceDeleteContinuationRejectsReplacementThroughAnotherTab() async throws {
    let fixture = try WorkspaceDeleteFixture()
    _ = fixture.runtime.selectedWorkspaceTabStore.createTab()
    let otherTabID = fixture.runtime.selectedWorkspaceTabStore.selectedTabID
    let firstToken = try await fixture.continuation(tabID: fixture.firstTabID)
    let replacementToken = try await fixture.continuation(tabID: otherTabID)

    fixture.adapter.closeResults[fixture.paneID] = .closed(fixture.paneID)
    let stale = try await fixture.confirm(firstToken, tabID: fixture.firstTabID)
    XCTAssertEqual(stale.data?["status"], .string("failed"))
    XCTAssertEqual(
      stale.data?["error"]?.objectValue?["diagnostic_code"],
      .string("stale_workspace_deletion_plan"))
    XCTAssertFalse(
      fixture.adapter.closeRequests.map(\.reason).contains(.userConfirmed(fixture.prompt.id)))

    let replacement = try await fixture.confirm(replacementToken, tabID: otherTabID)
    XCTAssertEqual(replacement.data?["status"], .string("succeeded"))
  }

  func testWorkspaceDeleteContinuationRejectsReplacementStartedByUI() async throws {
    let fixture = try WorkspaceDeleteFixture()
    let token = try await fixture.continuation(tabID: fixture.firstTabID)
    guard case .requiresConfirmation = fixture.runtime.deleteWorkspace(fixture.workspaceID) else {
      return XCTFail("Expected UI deletion to replace the plan and prompt")
    }

    fixture.adapter.closeResults[fixture.paneID] = .closed(fixture.paneID)
    let stale = try await fixture.confirm(token, tabID: fixture.firstTabID)
    XCTAssertEqual(stale.data?["status"], .string("failed"))
    XCTAssertEqual(
      stale.data?["error"]?.objectValue?["diagnostic_code"],
      .string("stale_workspace_deletion_plan"))
    XCTAssertEqual(fixture.adapter.closeRequests.map(\.reason), [.userRequested, .userRequested])
  }

  func testContextCurrentAndAddressedDispatchUseCanonicalTargets() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let address = fixture.validPaneAddress(
      workspace: "workspace:workspace-two",
      workspaceTab: "tab:tab-two-b",
      pane: "pane:pane-two-b-1"
    )

    let context = try fixture.response(
      from: endpoint,
      request: Self.request(address: address, intent: ["kind": "context.current"])
    )
    XCTAssertTrue(context.ok)
    XCTAssertEqual(
      context.target?["workspace"], "workspace:workspace-two")
    XCTAssertEqual(
      context.target?["workspace_tab"], "tab:tab-two-b")
    XCTAssertEqual(context.target?["pane"], "pane:pane-two-b-1")
    XCTAssertNil(context.data?["targets"])

    let run = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: address,
        intent: ["kind": "action.run", "action_id": "pane.focus"]
      )
    )
    XCTAssertTrue(run.ok)
    XCTAssertEqual(
      run.target?["workspace"], "workspace:workspace-two")
    XCTAssertNil(run.data?["targets"])
    XCTAssertEqual(fixture.workspaceStore.selectedWorkspaceID, "base")
    XCTAssertEqual(fixture.workspaceStore.selectedTabStore.selectedTabID, "tab-one-a")
  }

  func testContextCurrentReportsResolverDerivedLocalTerminalContext() throws {
    let fixture = LocalControlEndpointFixture()
    fixture.recordNvimProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/provider-cwd",
        instanceID: "nvim-1",
        lastSeenAt: fixture.now,
        staleAfter: fixture.now.addingTimeInterval(30).timeIntervalSince1970
      ),
      for: "pane-two-b-1"
    )
    let endpoint = fixture.endpoint()
    let address = fixture.validPaneAddress(
      workspace: "workspace:workspace-two",
      workspaceTab: "tab:tab-two-b",
      pane: "pane:pane-two-b-1"
    )

    let response = try fixture.response(
      from: endpoint,
      request: Self.request(address: address, intent: ["kind": "context.current"])
    )

    XCTAssertTrue(response.ok)
    let resolved = try XCTUnwrap(response.body?["resolved_terminal_context"]?.objectValue)
    XCTAssertEqual(resolved["pane_id"], .string("pane-two-b-1"))
    XCTAssertEqual(resolved["pane_kind"], .string("terminal"))
    XCTAssertEqual(resolved["cwd_source"], .string("nvim_plugin"))
    XCTAssertEqual(resolved["has_local_cwd"], .bool(true))
    XCTAssertEqual(resolved["has_remote_cwd"], .bool(false))
    XCTAssertNil(resolved["provider_generation"])
    XCTAssertTrue(
      resolved["provider_statuses"]?.arrayValue?.contains {
        $0.objectValue?["kind"] == .string("nvim")
          && $0.objectValue?["status"] == .string("available")
      } == true
    )
    XCTAssertEqual(response.body?["keyboard_owner_pane"], .null)
    XCTAssertEqual(response.body?["focused_pane"], .null)
    XCTAssertEqual(
      response.body?["delivery_target_pane"]?.objectValue?["kind"], .string("terminal"))
  }

  func testContextCurrentUsesAsyncPreflightForAddressedTmuxTerminalContext() async throws {
    let fixture = LocalControlEndpointFixture()
    let address = fixture.validPaneAddress()
    let endpoint = fixture.endpoint(
      contextPreflight: { context in
        fixture.recordTmuxProvider(Self.freshTmuxProvider(cwd: "/fresh-tmux"), for: "pane-one-a-1")
        return fixture.refreshedContext(for: context)
      }
    )

    let response = try await fixture.responseAsync(
      from: endpoint,
      request: Self.request(address: address, intent: ["kind": "context.current"])
    )

    XCTAssertTrue(response.ok)
    let resolved = try XCTUnwrap(response.body?["resolved_terminal_context"]?.objectValue)
    XCTAssertEqual(resolved["pane_id"], .string("pane-one-a-1"))
    XCTAssertEqual(resolved["cwd_source"], .string("tmux_active_pane"))
    XCTAssertEqual(resolved["has_local_cwd"], .bool(true))
    XCTAssertTrue(
      resolved["provider_statuses"]?.arrayValue?.contains {
        $0.objectValue?["kind"] == .string("tmux")
          && $0.objectValue?["status"] == .string("available")
      } == true
    )
  }

  func testContextCurrentFallsBackCleanlyWhenTmuxPreflightDegradesProvider() async throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint(
      contextPreflight: { context in
        fixture.recordTmuxProvider(Self.degradedTmuxProvider(), for: "pane-one-a-1")
        return fixture.refreshedContext(for: context)
      }
    )

    let response = try await fixture.responseAsync(
      from: endpoint,
      request: Self.request(
        address: fixture.validPaneAddress(), intent: ["kind": "context.current"])
    )

    XCTAssertTrue(response.ok)
    let resolved = try XCTUnwrap(response.body?["resolved_terminal_context"]?.objectValue)
    XCTAssertNotEqual(resolved["cwd_source"], .string("tmux_active_pane"))
    XCTAssertTrue(
      resolved["provider_statuses"]?.arrayValue?.contains {
        $0.objectValue?["kind"] == .string("tmux")
          && $0.objectValue?["status"] == .string("stale")
      } == true
    )
  }

  func testHelperOriginatedTmuxActionsRemainDisallowed() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(
        registry: try ActionRegistry(descriptors: [
          LocalControlEndpointFixture.descriptor(
            id: "tool.tmux.switch_window",
            fields: [
              "pane_id": ActionPayloadField(.string),
              "tmux_window_id": ActionPayloadField(.string),
            ]
          )
        ]))
    )

    let response = try fixture.response(
      from: endpoint,
      request: Self.request(
        source: ["kind": "helper", "tool": "tmux", "instance_id": "tmux-1"],
        address: fixture.validPaneAddress(),
        intent: [
          "kind": "action.run",
          "action_id": "tool.tmux.switch_window",
          "payload": [
            "pane_id": "pane-one-a-1",
            "tmux_window_id": "@5",
          ],
        ],
        requestID: "tmux-helper-action"
      )
    )

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.diagnosticCode, "action_not_allowlisted")
  }

}

extension LocalControlEndpointTests {

  private static func freshTmuxProvider(cwd: String) -> TmuxTerminalContextProviderSnapshot {
    TmuxTerminalContextProviderSnapshot(
      status: .available,
      socketPath: "/private/tmp/tmux-501/default",
      activeSessionID: "$1",
      activeWindowID: "@2",
      activePaneID: "%3",
      activePaneCWD: cwd,
      lastSeenAt: Date(timeIntervalSinceReferenceDate: 1_000),
      staleAfter: Date(timeIntervalSinceReferenceDate: 1_030).timeIntervalSince1970,
      capabilities: [.reportActivePane, .reportLocalCWD]
    )
  }

  private static func degradedTmuxProvider() -> TmuxTerminalContextProviderSnapshot {
    TmuxTerminalContextProviderSnapshot(
      status: .stale,
      socketPath: "/private/tmp/tmux-501/default",
      toolContext: TerminalToolContextSnapshot(
        providerKind: .tmux,
        displayDetails: ["tmux_timeout"]
      ),
      unavailableReasons: [.staleContext]
    )
  }
}

private final class LocalControlEndpointCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  func increment() {
    lock.lock()
    count += 1
    lock.unlock()
  }

  var value: Int {
    lock.lock()
    defer { lock.unlock() }
    return count
  }
}

@MainActor
private struct WorkspaceDeleteFixture {
  let runtime: IbudoRuntime
  let adapter = WorkspaceDeletionTerminalAdapter()
  let prompt = ActionConfirmationPrompt(
    id: "busy", title: "Busy terminal", message: "Close it?", destructive: true)
  let workspaceID: WorkspaceID
  let firstTabID: WorkspaceTabID
  let paneID: PaneContentID
  let endpoint: LocalControlEndpoint
  private let fixture = LocalControlEndpointFixture()

  init() throws {
    let traceRecorder = RuntimeLaunchBootstrapTests.testTraceRecorder()
    let adapter = self.adapter
    runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: RuntimeLaunchBootstrapTests.migratedDatabase(),
      runtimeTraceRecorder: traceRecorder,
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil })
    _ = runtime.createWorkspace(name: "Busy")
    let workspace = try XCTUnwrap(runtime.workspaceStore.selectedWorkspace)
    let tab = try XCTUnwrap(workspace.tabStore.selectedTab)
    let pane = try XCTUnwrap(tab.paneContents.first)
    workspaceID = workspace.id
    firstTabID = tab.id
    paneID = pane.id
    runtime.terminalRuntimeBootstrap.prepare(pane, in: tab.id)
    adapter.closeResults[pane.id] = .requiresConfirmation(prompt)
    let identity = runtime.localControlRuntimeIdentity
    endpoint = LocalControlEndpoint(
      identity: identity, workspaceStore: runtime.workspaceStore, bundleID: "test", pid: getpid(),
      bridge: LocalControlDispatchBridge(
        resolver: LocalControlTargetResolver(
          workspaceStore: runtime.workspaceStore, identity: identity),
        dispatcher: runtime.commandRoutingRuntime.dispatcher,
        runActionAsync: RuntimeLaunchBootstrap.localControlAsyncRunner(
          commandRoutingRuntime: runtime.commandRoutingRuntime,
          runtimeTraceRecorder: traceRecorder,
          postDispatchObserver: nil)),
      traceRecorder: LocalControlTraceRecorder(runtimeTraceRecorder: traceRecorder, identity: identity))
  }

  func continuation(tabID: WorkspaceTabID) async throws -> String {
    let challenge = try await run(tabID: tabID)
    XCTAssertEqual(challenge.data?["status"], .string("confirmation_required"))
    let token = try XCTUnwrap(string(challenge.data?["confirmation_token"]))
    let result = try await confirm(token, tabID: tabID)
    XCTAssertEqual(result.data?["status"], .string("failed"))
    XCTAssertEqual(result.data?["error"]?.objectValue?["code"], .string("confirmation_required"))
    return try XCTUnwrap(string(result.data?["confirmation"]?.objectValue?["confirmation_token"]))
  }

  func confirm(_ token: String, tabID: WorkspaceTabID) async throws -> LocalControlResponse {
    let accepted = try await run(tabID: tabID, token: token)
    let id = try XCTUnwrap(string(accepted.data?["operation_id"]))
    let request = LocalControlEndpointTests.request(
      intent: ["kind": "operation.status", "operation_id": id])
    var response = try await fixture.responseAsync(from: endpoint, request: request)
    for _ in 0..<100 where response.data?["status"] == .string("pending") {
      try await Task.sleep(for: .milliseconds(10))
      response = try await fixture.responseAsync(from: endpoint, request: request)
    }
    return response
  }

  private func string(_ value: LocalControlJSONValue?) -> String? {
    guard case .string(let text) = value else { return nil }
    return text
  }

  private func run(tabID: WorkspaceTabID, token: String? = nil) async throws -> LocalControlResponse
  {
    let identity = runtime.localControlRuntimeIdentity
    let address: [String: Any] = [
      "app_boot_id": identity.appBootID, "context_generation": identity.contextGeneration,
      "workspace": "workspace:\(workspaceID.rawValue)", "workspace_tab": "tab:\(tabID.rawValue)",
    ]
    var intent = ["kind": "action.run", "action_id": "workspace.delete"]
    intent["confirmation_token"] = token
    return try await fixture.responseAsync(
      from: endpoint, request: LocalControlEndpointTests.request(address: address, intent: intent))
  }
}
