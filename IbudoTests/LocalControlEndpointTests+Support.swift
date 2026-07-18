import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import XCTest

extension LocalControlEndpointTests {
  static func request(
    protocolName: String = "ibudo-control",
    source: [String: Any] = ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
    address: [String: Any]? = nil,
    intent: [String: Any],
    requestID: String = "request-1"
  ) -> [String: Any] {
    var envelope: [String: Any] = [
      "protocol": protocolName,
      "schema_version": 1,
      "request_id": requestID,
      "source": source,
      "intent": intent,
    ]
    if let address {
      envelope["address"] = address
    }
    return envelope
  }
}

extension LocalControlJSONValue {
  var objectValue: [String: LocalControlJSONValue]? {
    if case .object(let value) = self {
      return value
    }
    return nil
  }

  var arrayValue: [LocalControlJSONValue]? {
    if case .array(let value) = self {
      return value
    }
    return nil
  }
}

extension LocalControlNormalizedActionResult {
  var failure: LocalControlRequestError? {
    if case .failure(let failure) = self {
      return failure
    }
    return nil
  }

  func get() throws -> LocalControlNormalizedAction {
    switch self {
    case .success(let action):
      return action
    case .failure(let failure):
      throw failure
    }
  }
}

@MainActor
final class LocalControlEndpointFixture {
  let now = Date(timeIntervalSinceReferenceDate: 1_000)
  let workspaceStore: WorkspaceStore
  let identity: LocalControlRuntimeIdentity
  let traceLines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
  private var terminalContextProviders = TerminalContextProviderStore()
  private let tmuxIdentityRegistry = TmuxIdentityRegistry()
  private var existingTmuxPaneIDs: Set<String> = []

  init(duplicateBaseTabDisplayIndex: Bool = false) {
    let secondBaseTabIndex = duplicateBaseTabDisplayIndex ? 1 : 2
    workspaceStore = WorkspaceStore(
      restoredWorkspaces: [
        Self.workspace(
          id: "base",
          index: 1,
          selectedTabID: "tab-one-a",
          tabs: [
            Self.tab(id: "tab-one-a", index: 1, paneID: "pane-one-a-1", slotID: "slot-one-a-1"),
            Self.tab(
              id: "tab-one-b",
              index: secondBaseTabIndex,
              paneID: "pane-one-b-1",
              slotID: "slot-one-b-1"
            ),
          ],
          isDefault: true,
          now: now
        ),
        Self.workspace(
          id: "workspace-two",
          index: 2,
          selectedTabID: "tab-two-a",
          tabs: [
            Self.tab(id: "tab-two-a", index: 1, paneID: "pane-two-a-1", slotID: "slot-two-a-1"),
            Self.tab(id: "tab-two-b", index: 2, paneID: "pane-two-b-1", slotID: "slot-two-b-1"),
          ],
          isDefault: false,
          now: now
        ),
      ],
      selectedWorkspaceID: "base",
      now: now
    )
    identity = LocalControlRuntimeIdentity(
      appBootID: "boot-1",
      instanceID: "instance-1",
      now: { [now] in now }
    )
  }

  func bridge() -> LocalControlDispatchBridge {
    LocalControlDispatchBridge(
      resolver: LocalControlTargetResolver(
        workspaceStore: workspaceStore,
        identity: identity,
        terminalContextProviders: { [weak self] in
          self?.terminalContextProviders.snapshot() ?? TerminalContextProviderStore().snapshot()
        }
      ),
      dispatcher: ActionDispatcher(registry: Self.registry())
    )
  }

  func endpoint(
    dispatcher: ActionDispatcher? = nil,
    runAction: LocalControlActionRunner? = nil,
    contextPreflight: LocalControlContextReadPreflight? = nil,
    sourcePolicy: LocalControlSourcePolicy = LocalControlSourcePolicy(),
    nvimTmuxPaneProbe:
      (
        @MainActor (NvimTmuxTerminalSurfaceIdentity, PaneContentID) async
          -> LocalControlNvimTmuxIdentityValidationFailure?
      )? = nil
  ) -> LocalControlEndpoint {
    let dispatcher = dispatcher ?? ActionDispatcher(registry: Self.registry())
    return LocalControlEndpoint(
      identity: identity,
      workspaceStore: workspaceStore,
      bundleID: "com.ibudo.tests",
      pid: getpid(),
      bridge: LocalControlDispatchBridge(
        resolver: LocalControlTargetResolver(
          workspaceStore: workspaceStore,
          identity: identity,
          terminalContextProviders: { [weak self] in
            self?.terminalContextProviders.snapshot() ?? TerminalContextProviderStore().snapshot()
          }
        ),
        dispatcher: dispatcher,
        runAction: runAction
      ),
      traceRecorder: LocalControlTraceRecorder(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
        identity: identity
      ),
      nvimTraceRecorder: NvimRuntimeTraceRecorder(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue)
      ),
      tmuxTraceRecorder: TmuxRuntimeTraceRecorder(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue)
      ),
      nvimLifecycle: LocalControlNvimProviderLifecycle(
        tmuxIdentityValidator: LocalControlNvimTmuxIdentityValidator(
          currentRoute: { [weak self] paneID in
            self?.tmuxIdentityRegistry.identityHint(for: paneID)
          },
          paneValidationFailure: { [weak self] identity, paneID in
            if let nvimTmuxPaneProbe {
              return await nvimTmuxPaneProbe(identity, paneID)
            }
            return self?.existingTmuxPaneIDs.contains(identity.tmuxPaneID) == true
              ? nil
              : .paneMissing
          }
        ),
        register: { [weak self] provider, paneID in
          guard let self else { return false }
          let generation = terminalContextProviders.generation
          terminalContextProviders.recordNvimRegistration(provider, for: paneID)
          return terminalContextProviders.generation != generation
        },
        update: { [weak self] provider, paneID in
          guard let self else { return false }
          let generation = terminalContextProviders.generation
          terminalContextProviders.recordNvimUpdate(provider, for: paneID)
          return terminalContextProviders.generation != generation
        },
        heartbeat: {
          [weak self] surfaceIdentity, instanceID, lastSeenAt, staleAfter, receivedAt, paneID in
          guard let self else { return false }
          let generation = terminalContextProviders.generation
          terminalContextProviders.recordNvimHeartbeat(
            surfaceIdentity: surfaceIdentity,
            instanceID: instanceID,
            lastSeenAt: lastSeenAt,
            receivedAt: receivedAt,
            staleAfter: staleAfter,
            for: paneID
          )
          return terminalContextProviders.generation != generation
        },
        unregister: { [weak self] surfaceIdentity, instanceID, paneID in
          guard let self else { return false }
          let generation = terminalContextProviders.generation
          terminalContextProviders.unregisterNvimProvider(
            surfaceIdentity: surfaceIdentity,
            instanceID: instanceID,
            for: paneID
          )
          return terminalContextProviders.generation != generation
        },
        provider: { [weak self] surfaceIdentity, paneID in
          self?.terminalContextProviders.snapshot().nvimProvider(
            for: paneID,
            surfaceIdentity: surfaceIdentity
          )
            ?? NvimTerminalContextProviderSnapshot()
        },
        activeProvider: { [weak self] paneID in
          guard let self else {
            return NvimTerminalContextProviderSnapshot()
          }
          let snapshot = terminalContextProviders.snapshot()
          return snapshot.nvimProvider(
            for: paneID,
            tmuxProvider: snapshot.tmuxProvider(for: paneID),
            now: now
          )
        },
        surfaceIdentities: { [weak self] paneID in
          self?.terminalContextProviders.snapshot().nvimSurfaceIdentities(for: paneID) ?? []
        }
      ),
      tmuxLifecycle: LocalControlTmuxIdentityLifecycle(
        register: { [weak self] identity, instanceID in
          guard let self else { return .instanceMismatch }
          return tmuxIdentityRegistry.register(identity, instanceID: instanceID)
        },
        update: { [weak self] identity, instanceID in
          guard let self else { return .instanceMismatch }
          return tmuxIdentityRegistry.update(identity, instanceID: instanceID)
        },
        heartbeat: { [weak self] instanceID, observedAt, paneID in
          guard let self else { return false }
          guard tmuxIdentityRegistry.hasMatchingInstance(instanceID, for: paneID) else {
            return false
          }
          tmuxIdentityRegistry.heartbeat(
            instanceID: instanceID, observedAt: observedAt, for: paneID)
          return true
        },
        unregister: { [weak self] instanceID, paneID in
          guard let self else { return false }
          let generation = tmuxIdentityRegistry.generation
          tmuxIdentityRegistry.unregister(instanceID: instanceID, for: paneID)
          return tmuxIdentityRegistry.generation != generation
        },
        identityHint: { [weak self] paneID in
          self?.tmuxIdentityRegistry.identityHint(for: paneID)
        }
      ),
      contextPreflight: contextPreflight,
      sourcePolicy: sourcePolicy
    )
  }

  func recordNvimProvider(
    _ provider: NvimTerminalContextProviderSnapshot, for paneID: PaneContentID
  ) {
    terminalContextProviders.recordNvimProvider(provider, for: paneID)
    identity.recordContextMutation(from: workspaceStore)
  }

  func nvimProvider(for paneID: PaneContentID) -> NvimTerminalContextProviderSnapshot {
    let snapshot = terminalContextProviders.snapshot()
    return snapshot.nvimProvider(
      for: paneID,
      tmuxProvider: snapshot.tmuxProvider(for: paneID),
      now: now
    )
  }

  func nvimProvider(
    for paneID: PaneContentID,
    surfaceIdentity: NvimTerminalSurfaceIdentity
  ) -> NvimTerminalContextProviderSnapshot {
    terminalContextProviders.snapshot().nvimProvider(
      for: paneID,
      surfaceIdentity: surfaceIdentity
    )
  }

  func setExistingTmuxPanes(_ paneIDs: Set<String>) {
    existingTmuxPaneIDs = paneIDs
  }

  func providerGeneration() -> UInt64 {
    terminalContextProviders.generation
  }

  func tmuxProvider(for paneID: PaneContentID) -> TmuxTerminalContextProviderSnapshot {
    terminalContextProviders.snapshot().tmuxProvider(for: paneID)
  }

  func recordTmuxProvider(
    _ provider: TmuxTerminalContextProviderSnapshot, for paneID: PaneContentID
  ) {
    terminalContextProviders.recordTmuxProvider(provider, for: paneID)
    identity.recordContextMutation(from: workspaceStore)
  }

  private func terminalContextProviderSnapshot() -> TerminalContextProviderStoreSnapshot {
    terminalContextProviders.snapshot()
  }

  func tmuxIdentityHint(for paneID: PaneContentID) -> TmuxTerminalIdentityHint? {
    tmuxIdentityRegistry.identityHint(for: paneID)
  }

  func refreshedContext(for context: ActionContextSnapshot) -> ActionContextSnapshot {
    let providers = terminalContextProviderSnapshot()
    var refreshed = context
    if let focusedPane = context.keyboardOwnerPane {
      refreshed.keyboardOwnerPane = paneContext(
        id: focusedPane.id,
        index: focusedPane.index,
        kind: focusedPane.kind,
        title: focusedPane.title,
        providers: providers
      )
    }
    if let lastTerminalLikePane = context.lastTerminalLikePane {
      let terminalContext = terminalContext(
        paneID: lastTerminalLikePane.id,
        paneKind: context.keyboardOwnerPane?.id == lastTerminalLikePane.id
          ? context.keyboardOwnerPane?.kind ?? .terminal
          : .terminal,
        providers: providers
      )
      refreshed.lastTerminalLikePane = TerminalLikeActionContext(
        id: lastTerminalLikePane.id,
        localCWD: terminalContext.localCWD,
        remoteCWD: terminalContext.remoteCWD?.path,
        resolvedTerminalContext: terminalContext
      )
    }
    return refreshed
  }

  private func paneContext(
    id paneID: PaneContentID,
    index: Int,
    kind: PaneKind,
    title: String,
    providers: TerminalContextProviderStoreSnapshot
  ) -> PaneActionContext {
    let terminalContext =
      kind.isTerminalLike
      ? terminalContext(paneID: paneID, paneKind: kind, providers: providers)
      : nil
    return PaneActionContext(
      id: paneID,
      index: index,
      kind: kind,
      title: title,
      localCWD: terminalContext?.localCWD,
      remoteCWD: terminalContext?.remoteCWD?.path,
      resolvedTerminalContext: terminalContext
    )
  }

  private func terminalContext(
    paneID: PaneContentID,
    paneKind: PaneKind,
    providers: TerminalContextProviderStoreSnapshot
  ) -> ResolvedTerminalContextSnapshot {
    TerminalContextResolver.resolve(
      pane: PaneContentRecord(
        id: paneID,
        displayIndex: 1,
        kind: paneKind,
        terminalContext: TerminalPaneContext(
          requestedCWD: "/workspace/project",
          reportedCWD: "/workspace/project"
        ),
        fallbackTitle: "Terminal"
      ),
      workspaceID: "base",
      workspaceTabID: "tab-one-a",
      providers: providers,
      now: now
    )
  }

  func replacePane(id paneID: PaneContentID, in tabID: WorkspaceTabID, with pane: PaneContentRecord)
  {
    for workspace in workspaceStore.workspaces
    where workspace.tabStore.tabs.contains(where: { $0.id == tabID }) {
      _ = workspace.tabStore.replacePaneContent(paneID, with: pane, in: tabID)
      identity.recordContextMutation(from: workspaceStore)
      return
    }
  }

  func response(from endpoint: LocalControlEndpoint, request: [String: Any]) throws
    -> LocalControlResponse
  {
    try responseData(
      from: endpoint,
      data: JSONSerialization.data(withJSONObject: request)
    )
  }

  func responseData(from endpoint: LocalControlEndpoint, data: Data) throws -> LocalControlResponse
  {
    try JSONDecoder.localControl.decode(LocalControlResponse.self, from: endpoint.handle(data))
  }

  func responseAsync(from endpoint: LocalControlEndpoint, request: [String: Any]) async throws
    -> LocalControlResponse
  {
    try await responseDataAsync(
      from: endpoint,
      data: JSONSerialization.data(withJSONObject: request)
    )
  }

  private func responseDataAsync(from endpoint: LocalControlEndpoint, data: Data) async throws
    -> LocalControlResponse
  {
    try await JSONDecoder.localControl.decode(
      LocalControlResponse.self,
      from: endpoint.handleAsync(data)
    )
  }

  func validPaneAddress(
    workspace: String = "workspace:base",
    workspaceTab: String = "tab:tab-one-a",
    pane: String = "pane:pane-one-a-1"
  ) -> [String: Any] {
    [
      "window": "window:main",
      "workspace": workspace,
      "workspace_tab": workspaceTab,
      "pane": pane,
      "origin_workspace": workspace,
      "origin_workspace_tab": workspaceTab,
      "origin_pane": pane,
      "app_boot_id": identity.appBootID,
      "context_generation": identity.contextGeneration,
    ]
  }

  func validTabAddress() -> [String: Any] {
    [
      "window": "window:main",
      "workspace": "workspace:base",
      "workspace_tab": "tab:tab-one-a",
      "origin_workspace": "workspace:base",
      "origin_workspace_tab": "tab:tab-one-a",
      "app_boot_id": identity.appBootID,
      "context_generation": identity.contextGeneration,
    ]
  }

  func address(
    window: String? = nil,
    workspace: String? = nil,
    workspaceTab: String? = nil,
    pane: String? = nil,
    originWorkspace: String? = nil,
    originWorkspaceTab: String? = nil,
    originPane: String? = nil,
    appBootID: String? = nil,
    contextGeneration: Int? = nil
  ) -> LocalControlAddress {
    var address: [String: Any] = [:]
    address["window"] = window
    address["workspace"] = workspace
    address["workspace_tab"] = workspaceTab
    address["pane"] = pane
    address["origin_workspace"] = originWorkspace
    address["origin_workspace_tab"] = originWorkspaceTab
    address["origin_pane"] = originPane
    address["app_boot_id"] = appBootID
    address["context_generation"] = contextGeneration
    let envelope: [String: Any] = [
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "decode-address",
      "source": ["kind": "helper", "tool": "tests"],
      "address": address,
      "intent": ["kind": "app.ping"],
    ]
    let data = try! JSONSerialization.data(withJSONObject: envelope)
    return try! LocalControlRequest.decode(from: data).address!
  }

  static func registry() -> ActionRegistry {
    try! ActionRegistry(descriptors: [
      descriptor(
        id: "pane.focus",
        fields: [
          "workspace_tab_id": ActionPayloadField(.string),
          "pane_id": ActionPayloadField(.string),
        ]),
      descriptor(
        id: "pane.focus_left",
        fields: [
          "workspace_tab_id": ActionPayloadField(.string, required: false),
          "pane_id": ActionPayloadField(.string, required: false),
        ]),
      descriptor(
        id: "pane.focus_right",
        fields: [
          "workspace_tab_id": ActionPayloadField(.string, required: false),
          "pane_id": ActionPayloadField(.string, required: false),
        ]),
      descriptor(
        id: "pane.focus_up",
        fields: [
          "workspace_tab_id": ActionPayloadField(.string, required: false),
          "pane_id": ActionPayloadField(.string, required: false),
        ]),
      descriptor(
        id: "pane.focus_down",
        fields: [
          "workspace_tab_id": ActionPayloadField(.string, required: false),
          "pane_id": ActionPayloadField(.string, required: false),
        ]),
      descriptor(
        id: "pane.split_with_pane",
        fields: [
          "workspace_tab_id": ActionPayloadField(.string),
          "pane_id": ActionPayloadField(.string),
          "target_slot_id": ActionPayloadField(.string),
          "edge": ActionPayloadField(.string),
        ]),
      descriptor(
        id: "pane.rename",
        fields: [
          "workspace_tab_id": ActionPayloadField(.string, required: false),
          "pane_id": ActionPayloadField(.string, required: false),
          "title": ActionPayloadField(.string),
        ]),
      descriptor(
        id: "workspace_tab.goto",
        fields: [
          "index": ActionPayloadField(.number)
        ]),
      descriptor(
        id: "workspace_tab.select",
        fields: [
          "workspace_tab_id": ActionPayloadField(.string)
        ]),
    ])
  }

  static func descriptor(
    id: ActionID,
    fields: [String: ActionPayloadField],
    requiresConfirmation: Bool = false,
    handler: @escaping ActionHandler = { request, _, _ in
      .succeeded(ActionDispatchReceipt(actionID: request.id))
    }
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: id.rawValue,
      category: .pane,
      context: .workspaceTab,
      payloadSchema: ActionPayloadSchema(fields: fields),
      sideEffects: [],
      requiresConfirmation: requiresConfirmation,
      recordsActivity: false,
      availability: { _, _ in .available },
      handler: handler
    )
  }

  private static func workspace(
    id: WorkspaceID,
    index: Int,
    selectedTabID: WorkspaceTabID,
    tabs: [WorkspaceTabRecord],
    isDefault: Bool,
    now: Date
  ) -> RestoredWorkspaceRecord {
    RestoredWorkspaceRecord(
      id: id,
      displayIndex: index,
      name: isDefault ? "base" : "Workspace \(index)",
      isDefault: isDefault,
      selectedTabID: selectedTabID,
      tabs: tabs,
      createdAt: now,
      updatedAt: now
    )
  }

  private static func tab(
    id: WorkspaceTabID,
    index: Int,
    paneID: PaneContentID,
    slotID: PaneSlotID
  ) -> WorkspaceTabRecord {
    WorkspaceTabRecord(
      id: id,
      displayIndex: index,
      fallbackTitle: "Tab \(index)",
      layoutState: .initial(
        slotID: slotID, paneContentID: paneID, now: Date(timeIntervalSinceReferenceDate: 1_000)),
      paneContents: [
        PaneContentRecord(
          id: paneID,
          displayIndex: 1,
          kind: .terminal,
          terminalContext: TerminalPaneContext(requestedCWD: "/tmp"),
          fallbackTitle: "Terminal \(index)"
        )
      ],
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: paneID,
        lastFocusedTerminalLikePaneContentID: paneID,
        focusHistory: [paneID]
      ),
      createdAt: Date(timeIntervalSinceReferenceDate: 1_000),
      updatedAt: Date(timeIntervalSinceReferenceDate: 1_000)
    )
  }
}
