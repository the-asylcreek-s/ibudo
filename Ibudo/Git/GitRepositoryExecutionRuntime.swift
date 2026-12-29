import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoTerminalRuntime

struct GitFocusedRepositoryExecution: Sendable {
  let discovery: GitRepositoryDiscoveryResult
  let bundle: GitRepositoryServiceBundle?
}

@MainActor
final class GitRepositoryExecutionRuntime {
  struct RemoteSource {
    let receipt: GitRemoteExecutionReceipt
    let transport: any GitRemoteTransporting
    let githubTransport: (any GitHubRemoteTransporting)?
    /// What follows the repository on its host; nil for a transport that cannot.
    let watchStarter: (any GitRepositoryWatchStarting)?
    let isCurrent: @MainActor () -> Bool

    init(
      receipt: GitRemoteExecutionReceipt, transport: any GitRemoteTransporting,
      githubTransport: (any GitHubRemoteTransporting)? = nil,
      watchStarter: (any GitRepositoryWatchStarting)? = nil,
      isCurrent: @escaping @MainActor () -> Bool
    ) {
      self.receipt = receipt
      self.transport = transport
      self.githubTransport = githubTransport ?? (transport as? any GitHubRemoteTransporting)
      self.watchStarter = watchStarter ?? (transport as? any GitRepositoryWatchStarting)
      self.isCurrent = isCurrent
    }
    @MainActor static func commentRecovery(
      _ comment: ComposerSourceComment, live: ResolvedTerminalContextSnapshot,
      registry: TerminalRuntimeRegistry, trace: RuntimeTraceRecorder
    ) -> Self? {
      guard let context = comment.diffProvenance?.diffContext,
        let target = comment.remoteTarget?.rebindingManagedSSHConnection(to: live.contextTarget),
        let (receipt, transport, isCurrent) = try? registry.captureGitExecution(target: target),
        receipt.endpoint == context.repositoryID.endpoint
      else { return nil }
      return .init(
        receipt: receipt, transport: GitObservedRemoteTransport(transport: transport, recorder: trace),
        isCurrent: isCurrent)
    }

  }

  private struct RetainedDiscovery {
    let target: GitFocusedRepoTarget
    let result: GitRepositoryDiscoveryResult
    let remoteBackend: GitRemoteRepositoryDiscoveryBackend?
  }

  private var followedTabID: WorkspaceTabID?
  private var discoveryRequests: [WorkspaceTabID: (id: GitRequestID, paneID: PaneContentID)] = [:]
  private var discoveries: [WorkspaceTabID: RetainedDiscovery] = [:]
  let repositoryStatuses = GitRepositoryStatusRuntime()
  private let diagnostics: GitDiagnostics?
  private let server: ServerGitService?
  private let isActive: @MainActor () -> Bool
  private var operationBundles: [GitOperationID: GitRepositoryServiceBundle] = [:]
  private let repositoryStore: GitRepositoryStore
  private let operationQueue: GitOperationQueue
  private let captureRemote: @MainActor (ResolvedTerminalContextSnapshot) throws -> RemoteSource
  private var sources: [PaneContentID: (String, RemoteSource)] = [:]
  private var selected: [WorkspaceTabID: [GitRepositoryDiscoveryContext: GitRepositoryID]] = [:]
  private var focused: [WorkspaceTabID: GitRepositoryServiceBundle] = [:]
  private var captured: [PaneContentID: GitRepositoryServiceBundle] = [:]
  private var activeCapturedPaneIDs: Set<PaneContentID> = []
  private var capturedContexts: [PaneContentID: DiffPaneContext] = [:]
  private var commentRecoverySources: [PaneContentID: RemoteSource] = [:]
  /// Binding and availability take several round trips over SSH. A backend stays valid while the
  /// source that produced it is still the pane's current source.
  private var githubBackends:
    [GitRepositoryID: (paneID: PaneContentID, sourceID: String, backend: GitHubRemoteBackend)] = [:]
  var didRecoverCapturedSource: @MainActor (PaneContentID, GitRepositoryID, PaneContentID) -> Void =
    { _, _, _ in }
  var currentRemoteContext: @MainActor (PaneContentID) -> ResolvedTerminalContextSnapshot? = { _ in
    nil
  }
  /// The source SSH pane's session at a preview or diff root, whatever its terminal's cwd is now.
  var remoteRootContext: @MainActor (RemoteFileLocation) -> ResolvedTerminalContextSnapshot? = {
    _ in nil
  }
  var remoteRecoveryContexts:
    @MainActor (GitRepositoryEndpoint) -> [ResolvedTerminalContextSnapshot] = { _ in [] }
  var contextGeneration: GitRemoteSyncService.ContextGeneration = { _ in nil }
  var executionContextMatches: GitRemoteSyncService.ExecutionContextMatches?

  init(
    repositoryStore: GitRepositoryStore, operationQueue: GitOperationQueue,
    diagnostics: GitDiagnostics? = nil, server: ServerGitService? = nil,
    isActive: @escaping @MainActor () -> Bool = { true },
    captureRemote: @escaping @MainActor (ResolvedTerminalContextSnapshot) throws -> RemoteSource
  ) {
    self.diagnostics = diagnostics
    self.server = server
    self.isActive = isActive
    self.repositoryStore = repositoryStore
    self.operationQueue = operationQueue
    self.captureRemote = captureRemote
    repositoryStatuses.isCurrent = { [weak self] in
      guard let self, isActive(), let target = repositoryStatuses.target,
        followedTabID == target.workspaceTabID,
        let retained = discoveries[target.workspaceTabID],
        retained.target.hasSameRetargetIdentity(as: target)
      else { return false }
      guard target.endpoint != nil && target.endpoint != .local else {
        guard let server else { return true }
        return retained.result.repositories.allSatisfy { server.hasCurrentBinding(for: $0) }
      }
      return sources[target.sourcePaneContentID]?.0 == target.executionID
        && sources[target.sourcePaneContentID]?.1.isCurrent() == true
    }
  }

  func remoteSource(for context: ResolvedTerminalContextSnapshot) throws -> (
    String, GitRepositoryEndpoint
  ) {
    if let source = sources[context.paneContentID],
      source.1.receipt.terminalTarget == context.contextTarget, source.1.isCurrent()
    {
      return (source.0, source.1.receipt.endpoint)
    }
    let source = try captureRemote(context)
    let id = UUID().uuidString
    sources[context.paneContentID] = (id, source)
    return (id, source.receipt.endpoint)
  }

  func isCurrent(_ bundle: GitRepositoryServiceBundle) -> Bool {
    guard isActive() else { return false }
    if let binding = bundle.serverBinding { return server?.isCurrent(binding) == true }
    guard let receipt = bundle.receipt else { return server == nil }
    if commentRecoverySources.contains(where: { paneID, source in
      captured[paneID] === bundle && source.receipt.terminalTarget == receipt.terminalTarget && source.isCurrent()
    }) { return true }
    guard let source = sources[receipt.terminalTarget.paneContentID]?.1,
      source.receipt.hasSameConnection(as: receipt)
    else { return false }
    return source.isCurrent()
  }

  /// The connection that follows an SSH repository on its host: the pane the repository's bundle was
  /// bound through when one is current, otherwise any current source of the same host.
  func watchStarter(for repositoryID: GitRepositoryID) -> (any GitRepositoryWatchStarting)? {
    guard case .ssh = repositoryID.endpoint else { return nil }
    let candidates = sources.filter {
      $0.value.1.receipt.endpoint == repositoryID.endpoint && $0.value.1.watchStarter != nil
        && $0.value.1.isCurrent()
    }
    let bound = (Array(focused.values) + Array(captured.values))
      .filter { $0.repositoryID == repositoryID }
      .compactMap { $0.receipt?.terminalTarget.paneContentID }
    let paneID =
      bound.first(where: { candidates[$0] != nil })
      ?? candidates.keys.min { $0.rawValue < $1.rawValue }
    return paneID.flatMap { candidates[$0]?.1.watchStarter }
  }

  func githubBackend(for repositoryID: GitRepositoryID) async -> GitHubRemoteBackend? {
    if repositoryID.endpoint == .local, let server {
      guard let binding = try? await server.binding(for: repositoryID) else {
        return GitHubRemoteBackend(unavailable: repositoryID)
      }
      return GitHubRemoteBackend(server: server, binding: binding)
    }
    guard case .ssh = repositoryID.endpoint else { return nil }
    if let cached = githubBackends[repositoryID] {
      if let source = sources[cached.paneID], source.0 == cached.sourceID, source.1.isCurrent() {
        return cached.backend
      }
      githubBackends[repositoryID] = nil
    }
    for context in remoteRecoveryContexts(repositoryID.endpoint) {
      _ = try? remoteSource(for: context)
    }
    let candidates = sources.values.filter {
      $0.1.receipt.endpoint == repositoryID.endpoint && $0.1.isCurrent()
    }.sorted {
      $0.1.receipt.terminalTarget.paneContentID.rawValue
        < $1.1.receipt.terminalTarget.paneContentID.rawValue
    }
    for (sourceID, source) in candidates {
      guard let transport = source.githubTransport,
        let receipt = GitRemoteExecutionReceipt(
          endpoint: repositoryID.endpoint,
          terminalTarget: source.receipt.terminalTarget, repositoryRoot: repositoryID.root)
      else { continue }
      let discovery = GitRemoteRepositoryDiscoveryBackend(
        receipt: source.receipt, transport: source.transport)
      guard
        let binding = try? await discovery.bindCapturedRepository(
          repositoryID,
          requestID: GitRequestID(UUID().uuidString)), source.isCurrent(),
        sources[source.receipt.terminalTarget.paneContentID]?.0 == sourceID
      else { continue }
      let backend = GitHubRemoteBackend(transport: transport, receipt: receipt, binding: binding)
      guard await backend.isAvailable(), source.isCurrent(),
        sources[source.receipt.terminalTarget.paneContentID]?.0 == sourceID
      else { continue }
      githubBackends = githubBackends.filter { _, entry in
        sources[entry.paneID]?.0 == entry.sourceID && sources[entry.paneID]?.1.isCurrent() == true
      }
      githubBackends[repositoryID] = (
        source.receipt.terminalTarget.paneContentID, sourceID, backend
      )
      return backend
    }
    return nil
  }

  /// `remote` is the live SSH pane behind the focused source, or nil for a local source.
  func matches(_ model: GitFocusedRepoRuntimeModel, remote: ResolvedTerminalContextSnapshot?)
    -> Bool
  {
    guard let bundle = model.executionBundle else { return remote == nil }
    guard let receipt = bundle.receipt else { return remote == nil && isCurrent(bundle) }
    guard let remote else { return false }
    return receipt.terminalTarget == remote.contextTarget
      && sources[remote.paneContentID]?.1.receipt.hasSameConnection(as: receipt) == true
      && sources[remote.paneContentID]?.1.isCurrent() == true
  }

  private func discoveryContext(_ target: GitFocusedRepoTarget) -> GitRepositoryDiscoveryContext {
    if server != nil, target.endpoint == nil || target.endpoint == .local {
      return GitRepositoryDiscoveryContext(serverPath: target.localCWD)
    }
    return GitRepositoryDiscoveryContext(path: target.localCWD, endpoint: target.endpoint ?? .local)
  }

  func resolve(
    _ target: GitFocusedRepoTarget, selecting repositoryID: GitRepositoryID? = nil,
    requestID: GitRequestID
  ) async throws
    -> GitFocusedRepositoryExecution
  {
    beginFollowing(tabID: target.workspaceTabID)
    let context = discoveryContext(target)
    discoveryRequests[target.workspaceTabID] = (requestID, target.sourcePaneContentID)
    defer {
      if discoveryRequests[target.workspaceTabID]?.id == requestID {
        discoveryRequests[target.workspaceTabID] = nil
      }
    }
    if let repositoryID,
      let execution = try await resolveSelection(repositoryID, target: target, requestID: requestID)
    {
      return execution
    }
    if discoveryRequests[target.workspaceTabID]?.id == requestID {
      discoveries[target.workspaceTabID] = nil
      repositoryStatuses.stop()
    }
    let (execution, remoteBackend) = try await discoverExecution(
      target, context: context, selection: selection(for: target.workspaceTabID, in: context),
      requestID: requestID)
    let discovery = execution.discovery
    if discoveryRequests[target.workspaceTabID]?.id == requestID,
      discovery.error == nil, !discovery.repositories.isEmpty
    {
      discoveries[target.workspaceTabID] = RetainedDiscovery(
        target: target, result: discovery, remoteBackend: remoteBackend)
      if followedTabID == target.workspaceTabID {
        repositoryStatuses.discover(discovery, target: target)
      }
    }
    return execution
  }

  func resolveForRead(
    _ target: GitFocusedRepoTarget, requestID: GitRequestID
  ) async throws -> GitFocusedRepositoryExecution {
    let context = discoveryContext(target)
    let (execution, _) = try await discoverExecution(
      target, context: context, selection: selection(for: target.workspaceTabID, in: context),
      requestID: requestID)
    return execution
  }

  private func selection(
    for tabID: WorkspaceTabID, in context: GitRepositoryDiscoveryContext
  ) -> GitRepositoryDiscoverySelection? {
    selected[tabID]?[context].map {
      GitRepositoryDiscoverySelection(context: context, repositoryID: $0)
    }
  }

  private func discoverExecution(
    _ target: GitFocusedRepoTarget, context: GitRepositoryDiscoveryContext,
    selection: GitRepositoryDiscoverySelection?, requestID: GitRequestID
  ) async throws -> (GitFocusedRepositoryExecution, GitRemoteRepositoryDiscoveryBackend?) {
    guard isActive() else { throw GitRemoteTransportError.staleContext }
    let discovery: GitRepositoryDiscoveryResult
    var remoteBackend: GitRemoteRepositoryDiscoveryBackend?
    let bundle: GitRepositoryServiceBundle?
    if case .ssh = context.endpoint {
      guard let (id, source) = sources[target.sourcePaneContentID],
        id == target.executionID, source.isCurrent()
      else { throw GitRemoteTransportError.staleContext }
      let backend = GitRemoteRepositoryDiscoveryBackend(
        receipt: source.receipt, transport: source.transport)
      remoteBackend = backend
      do {
        discovery = try await GitRepositoryDiscoveryService(backend: backend).discover(
          in: context, selection: selection, requestID: requestID)
      } catch GitRemoteTransportError.missingGit {
        guard source.isCurrent(), sources[target.sourcePaneContentID]?.0 == id else {
          throw GitRemoteTransportError.staleContext
        }
        return (Self.missingGitExecution(context: context), nil)
      }
      guard source.isCurrent(), sources[target.sourcePaneContentID]?.0 == id else {
        throw GitRemoteTransportError.staleContext
      }
      if let repositoryID = discovery.selectedRepositoryID,
        let binding = await backend.binding(for: repositoryID)
      {
        bundle = try GitRepositoryServiceBundle(
          repositoryID: repositoryID, receipt: source.receipt, binding: binding,
          transport: source.transport,
          repositoryStore: repositoryStore, operationQueue: operationQueue,
          contextGeneration: contextGeneration, executionContextMatches: executionContextMatches)
      } else {
        bundle = nil
      }
    } else if let server {
      let bindings: [ServerGitRepositoryBinding]
      do {
        bindings = try await server.discover(path: context.path)
      } catch GitRemoteTransportError.missingGit {
        return (Self.missingGitExecution(context: context), nil)
      }
      discovery = GitRepositoryDiscoveryResult(
        context: context, repositories: bindings.map(\.repositoryID),
        selection: selection)
      bundle = bindings.first(where: { $0.repositoryID == discovery.selectedRepositoryID }).map {
        GitRepositoryServiceBundle(
          server: server, binding: $0, repositoryStore: repositoryStore,
          operationQueue: operationQueue, diagnostics: diagnostics,
          contextGeneration: contextGeneration, executionContextMatches: executionContextMatches)
      }
    } else {
      discovery = try await GitRepositoryDiscoveryService().discover(
        in: context, selection: selection, requestID: requestID)
      bundle = try discovery.selectedRepositoryID.map {
        try GitRepositoryServiceBundle(
          localRepositoryID: $0, repositoryStore: repositoryStore, operationQueue: operationQueue,
          diagnostics: diagnostics,
          contextGeneration: contextGeneration, executionContextMatches: executionContextMatches)
      }
    }
    guard isActive(), bundle.map(isCurrent) != false else {
      throw GitRemoteTransportError.staleContext
    }
    return (GitFocusedRepositoryExecution(discovery: discovery, bundle: bundle), remoteBackend)
  }

  /// Git is not installed on the host. The unavailable state is recheckable, so a later install
  /// is picked up without a restart.
  private static func missingGitExecution(
    context: GitRepositoryDiscoveryContext
  ) -> GitFocusedRepositoryExecution {
    GitFocusedRepositoryExecution(
      discovery: GitRepositoryDiscoveryResult(
        context: context, repositories: [],
        error: GitContractError(
          code: .gitUnavailable, diagnosticCode: "git_missing",
          retrySuitability: .retryAfterUserAction,
          message: "Git is not installed on this host.")),
      bundle: nil)
  }

  /// Focus moved to another folder of the repository already shown: keep the retained discovery
  /// for the new folder so a later retarget of it can still reuse the execution.
  func adoptDiscovery(_ discovery: GitRepositoryDiscoveryResult, for target: GitFocusedRepoTarget) {
    guard let retained = discoveries[target.workspaceTabID] else { return }
    discoveries[target.workspaceTabID] = RetainedDiscovery(
      target: target, result: discovery, remoteBackend: retained.remoteBackend)
    if followedTabID == target.workspaceTabID { repositoryStatuses.discover(discovery, target: target) }
  }

  // Focus can change without changing the directory or the authenticated Git connection.
  // Rebind ownership synchronously so the panel never disables itself for rediscovery.
  func retainedExecution(
    for target: GitFocusedRepoTarget, using bundle: GitRepositoryServiceBundle?
  ) -> GitFocusedRepositoryExecution? {
    guard followedTabID == target.workspaceTabID, discoveryRequests[target.workspaceTabID] == nil,
      let retained = discoveries[target.workspaceTabID],
      retained.target.hasSameRepositorySource(as: target),
      let bundle, focused[target.workspaceTabID] === bundle, isCurrent(bundle),
      retained.result.repositories.contains(bundle.repositoryID),
      bundle.repositoryID.endpoint == (target.endpoint ?? .local),
      retained.result.context == discoveryContext(target)
    else { return nil }
    if case .ssh = bundle.repositoryID.endpoint {
      guard let source = sources[target.sourcePaneContentID], source.0 == target.executionID,
        source.1.isCurrent()
      else { return nil }
    }
    let discovery = GitRepositoryDiscoveryResult(
      context: retained.result.context, repositories: retained.result.repositories,
      selection: GitRepositoryDiscoverySelection(
        context: retained.result.context, repositoryID: bundle.repositoryID))
    discoveries[target.workspaceTabID] = RetainedDiscovery(
      target: target, result: discovery, remoteBackend: retained.remoteBackend)
    repositoryStatuses.updateSource(target)
    return GitFocusedRepositoryExecution(discovery: discovery, bundle: bundle)
  }

  private func resolveSelection(
    _ repositoryID: GitRepositoryID, target: GitFocusedRepoTarget, requestID: GitRequestID
  ) async throws -> GitFocusedRepositoryExecution? {
    guard let retained = discoveries[target.workspaceTabID],
      retained.target.hasSameRetargetIdentity(as: target),
      retained.result.repositories.contains(repositoryID)
    else { return nil }
    guard let bundle = try await discoveredBundle(repositoryID, retained: retained) else {
      return nil
    }
    guard isCurrent(bundle) else { throw GitRemoteTransportError.staleContext }
    let validation = await bundle.commandRunner.run(
      GitCommandRequest(
        repoRoot: repositoryID.root, repositoryID: repositoryID,
        arguments: ["rev-parse", "--path-format=absolute", "--show-toplevel"], timeout: 3,
        requestID: requestID))
    guard isCurrent(bundle) else { throw GitRemoteTransportError.staleContext }
    guard validation.succeeded, !validation.stdoutTruncated,
      let root = String(data: validation.stdout, encoding: .utf8)?.trimmingCharacters(
        in: .newlines),
      root.hasPrefix("/"), GitRepositoryPath.lexicalRoot(root) == repositoryID.root
    else { return nil }
    let selection = GitRepositoryDiscoverySelection(
      context: retained.result.context, repositoryID: repositoryID)
    return GitFocusedRepositoryExecution(
      discovery: GitRepositoryDiscoveryResult(
        context: retained.result.context, repositories: retained.result.repositories,
        selection: selection), bundle: bundle)
  }

  private func discoveredBundle(
    _ repositoryID: GitRepositoryID, retained: RetainedDiscovery
  ) async throws -> GitRepositoryServiceBundle? {
    let target = retained.target
    let bundle: GitRepositoryServiceBundle
    if let backend = retained.remoteBackend {
      guard let (id, source) = sources[target.sourcePaneContentID],
        id == target.executionID, source.isCurrent()
      else { throw GitRemoteTransportError.staleContext }
      guard let binding = await backend.binding(for: repositoryID) else { return nil }
      bundle = try GitRepositoryServiceBundle(
        repositoryID: repositoryID, receipt: source.receipt, binding: binding,
        transport: source.transport,
        repositoryStore: repositoryStore, operationQueue: operationQueue,
        contextGeneration: contextGeneration, executionContextMatches: executionContextMatches)
    } else if let server {
      let binding = try await server.binding(for: repositoryID)
      bundle = GitRepositoryServiceBundle(
        server: server, binding: binding, repositoryStore: repositoryStore,
        operationQueue: operationQueue, diagnostics: diagnostics,
        contextGeneration: contextGeneration, executionContextMatches: executionContextMatches)
    } else {
      bundle = try GitRepositoryServiceBundle(
        localRepositoryID: repositoryID, repositoryStore: repositoryStore,
        operationQueue: operationQueue,
        diagnostics: diagnostics, contextGeneration: contextGeneration,
        executionContextMatches: executionContextMatches)
    }
    return bundle
  }

  func refresh(
    _ request: GitCoalescedRefreshRequest, using bundle: GitRepositoryServiceBundle
  ) async -> GitRepositoryRefreshOutcome {
    guard request.effect.triggers == [.discovery], request.consumerReceipts.isEmpty else {
      return await bundle.refresh.refresh(request: request)
    }
    let target = repositoryStatuses.target
    let service = GitRepositoryRefreshService(
      repositoryStore: repositoryStore, commandRunner: bundle.commandRunner,
      diagnostics: bundle.repositoryID.endpoint == .local ? diagnostics : nil,
      beforeStoreAcceptance: { [weak self] in
        await MainActor.run {
          guard let self, let target,
            self.repositoryStatuses.target?.hasSameRetargetIdentity(as: target) == true,
            self.repositoryStatuses.contains(bundle.repositoryID), self.isCurrent(bundle)
          else {
            request.ownershipLease.cancel()
            return
          }
        }
      })
    return await service.refresh(request: request)
  }

  func publishRepositoryStatus(_ result: GitCoalescedRefreshResult) {
    if let receipt = result.outcome?.executionReceipt {
      guard let source = sources[receipt.terminalTarget.paneContentID]?.1,
        source.receipt.hasSameConnection(as: receipt), source.isCurrent()
      else { return }
    } else if result.request.acquisition.repositoryID.endpoint != .local {
      return
    }
    repositoryStatuses.update(result.outcome?.model)
  }

  func beginFollowing(tabID: WorkspaceTabID?, polls: Bool? = nil) {
    if let polls { repositoryStatuses.polls = polls }
    guard followedTabID != tabID else { return }
    if let previous = followedTabID { discoveryRequests[previous] = nil }
    followedTabID = tabID
    repositoryStatuses.stop()
  }

  func followRepositoryStatuses(tabID: WorkspaceTabID?, polls: Bool) {
    guard followedTabID == tabID else { return }
    if repositoryStatuses.target?.workspaceTabID != tabID { repositoryStatuses.stop() }
    if let tabID, let retained = discoveries[tabID], repositoryStatuses.target == nil,
      polls, let bundle = focused[tabID], isCurrent(bundle)
    {
      repositoryStatuses.discover(retained.result, target: retained.target)
      repositoryStatuses.select(bundle.repositoryID)
    }
    repositoryStatuses.follow(tabID: tabID, polls: polls)
  }

  func publish(_ bundle: GitRepositoryServiceBundle?, for tabID: WorkspaceTabID) {
    focused[tabID] = bundle
    if bundle == nil {
      discoveryRequests[tabID] = nil
      discoveries[tabID] = nil
    }
    if bundle == nil, repositoryStatuses.target?.workspaceTabID == tabID {
      repositoryStatuses.stop()
    }
  }

  func select(
    _ repositoryID: GitRepositoryID, in context: GitRepositoryDiscoveryContext,
    tabID: WorkspaceTabID
  ) {
    selected[tabID, default: [:]][context] = repositoryID
    if repositoryStatuses.target?.workspaceTabID == tabID {
      repositoryStatuses.select(repositoryID)
    }
  }

  func operationBundle(for id: GitOperationID) -> GitRepositoryServiceBundle? {
    operationBundles[id]
  }

  func bindOperation(_ id: GitOperationID, bundle: GitRepositoryServiceBundle?) {
    operationBundles[id] = bundle
  }

  func bundle(for request: GitCoalescedRefreshRequest) async -> GitRepositoryServiceBundle? {
    let id = request.acquisition.repositoryID
    for operationID in request.effect.operationIDs.sorted(by: { $0.rawValue < $1.rawValue }) {
      if let bundle = operationBundles[operationID], bundle.repositoryID == id { return bundle }
    }
    if id.endpoint != .local, request.effect.triggers.contains(.mutation) { return nil }
    for receipt in request.consumerReceipts {
      let bundle: GitRepositoryServiceBundle?
      switch receipt {
      case .sidebar(let sidebar):
        let candidate = focused[sidebar.workspaceTabID]
        bundle =
          candidate?.receipt == nil
            || candidate?.receipt?.terminalTarget.paneContentID == sidebar.sourcePaneContentID
          ? candidate : nil
      case .diffPane(let changes):
        bundle = await resolveCapturedBundle(for: changes.paneContentID)
      }
      if let bundle, bundle.repositoryID == id, isCurrent(bundle) { return bundle }
    }
    if request.effect.triggers.contains(.discovery), repositoryStatuses.contains(id),
      let target = repositoryStatuses.target, let retained = discoveries[target.workspaceTabID],
      let bundle = try? await discoveredBundle(id, retained: retained), isCurrent(bundle),
      repositoryStatuses.contains(id),
      repositoryStatuses.target?.hasSameRetargetIdentity(as: target) == true
    {
      repositoryStatuses.own(request)
      return bundle
    }
    return nil
  }

  func capture(_ bundle: GitRepositoryServiceBundle, paneID: PaneContentID) {
    if let original = captured[paneID] {
      guard original.repositoryID == bundle.repositoryID,
        original.receipt?.terminalTarget.paneContentID
          == bundle.receipt?.terminalTarget.paneContentID,
        isCurrent(bundle)
      else { return }
    }
    captured[paneID] = bundle
    activeCapturedPaneIDs.insert(paneID)
  }

  func bindCapturedSource(for context: DiffPaneContext, paneID: PaneContentID)
    -> GitRepositoryServiceBundle?
  {
    activeCapturedPaneIDs.insert(paneID)
    capturedContexts[paneID] = context
    if let bundle = captured[paneID] { return bundle }
    let bundle: GitRepositoryServiceBundle?
    if let existing = captureSource(for: context) {
      bundle = existing
    } else if context.repositoryID.endpoint == .local, server == nil {
      bundle = try? GitRepositoryServiceBundle(
        localRepositoryID: context.repositoryID, repositoryStore: repositoryStore,
        operationQueue: operationQueue, diagnostics: diagnostics,
        contextGeneration: contextGeneration, executionContextMatches: executionContextMatches)
    } else {
      bundle = nil
    }
    guard let bundle else { return nil }
    capture(bundle, paneID: paneID)
    return bundle
  }

  func prepareCommentRecovery(_ source: RemoteSource, paneID: PaneContentID) {
    commentRecoverySources[paneID] = source
  }

  func resolveCapturedBundle(for paneID: PaneContentID) async -> GitRepositoryServiceBundle? {
    guard isActive(), activeCapturedPaneIDs.contains(paneID) else { return nil }
    let original = captured[paneID]
    let commentSource = commentRecoverySources[paneID]
    if let original, isCurrent(original),
      commentSource == nil || commentSource?.receipt.terminalTarget == original.receipt?.terminalTarget
    { return original }
    if let server, let id = original?.repositoryID ?? capturedContexts[paneID]?.repositoryID,
      id.endpoint == .local
    {
      guard let binding = try? await server.binding(for: id), isActive(),
        activeCapturedPaneIDs.contains(paneID)
      else { return nil }
      let bundle = GitRepositoryServiceBundle(
        server: server, binding: binding, repositoryStore: repositoryStore,
        operationQueue: operationQueue, diagnostics: diagnostics,
        contextGeneration: contextGeneration, executionContextMatches: executionContextMatches)
      captured[paneID] = bundle
      return bundle
    }
    guard let repositoryID = original?.repositoryID ?? capturedContexts[paneID]?.repositoryID,
      case .ssh = repositoryID.endpoint,
      let sourcePaneID = original?.receipt?.terminalTarget.paneContentID
        ?? capturedContexts[paneID]?.sourcePaneContentID
    else { return nil }
    let candidates: [(source: RemoteSource, discoveryID: String?)]
    if let commentSource {
      guard commentSource.receipt.endpoint == repositoryID.endpoint, commentSource.isCurrent()
      else { return nil }
      candidates = [(commentSource, nil)]
    } else {
      var contexts = remoteRecoveryContexts(repositoryID.endpoint).filter {
        $0.paneContentID != sourcePaneID && $0.contextTarget.locality == .remote
          && $0.contextTarget.remoteTool == nil && $0.cwdSource == .sshRemote
      }.sorted { $0.paneContentID.rawValue < $1.paneContentID.rawValue }
      if let context = currentRemoteContext(sourcePaneID) { contexts.insert(context, at: 0) }
      candidates = contexts.compactMap { context in
        guard let (id, endpoint) = try? remoteSource(for: context), endpoint == repositoryID.endpoint,
          let source = sources[context.paneContentID]?.1, source.isCurrent(),
          context.contextTarget.path != nil
        else { return nil }
        return (source, id)
      }
    }
    for (source, discoveryID) in candidates {
      let sourcePane = source.receipt.terminalTarget.paneContentID
      do {
        let backend = GitRemoteRepositoryDiscoveryBackend(
          receipt: source.receipt, transport: source.transport)
        guard
          let binding = try await backend.bindCapturedRepository(
            repositoryID, requestID: GitRequestID(UUID().uuidString)), source.isCurrent()
        else { continue }
        if let discoveryID {
          guard sources[sourcePane]?.0 == discoveryID, commentRecoverySources[paneID] == nil
          else { continue }
        } else {
          guard commentRecoverySources[paneID]?.receipt == source.receipt else { continue }
        }
        guard isActive(), activeCapturedPaneIDs.contains(paneID) else { return nil }
        let current = captured[paneID]
        if current !== original { return current.flatMap { isCurrent($0) ? $0 : nil } }
        guard current != nil || capturedContexts[paneID]?.repositoryID == repositoryID else {
          return nil
        }
        let bundle = try GitRepositoryServiceBundle(
          repositoryID: repositoryID, receipt: source.receipt, binding: binding,
          transport: source.transport,
          repositoryStore: repositoryStore, operationQueue: operationQueue,
          contextGeneration: contextGeneration, executionContextMatches: executionContextMatches)
        captured[paneID] = bundle
        didRecoverCapturedSource(paneID, repositoryID, sourcePane)
        return bundle
      } catch { continue }
    }
    return nil
  }

  func unavailableRefresh(for request: GitCoalescedRefreshRequest) async
    -> GitRepositoryRefreshOutcome
  {
    let id = request.acquisition.repositoryID
    let model = await repositoryStore.model(for: id)
    return GitRepositoryRefreshOutcome(
      request: GitRefreshRequest(
        repoRoot: id.root, repositoryID: id,
        requestID: GitRequestID(UUID().uuidString),
        refreshGeneration: request.acquisition.generation),
      snapshot: model?.currentSnapshot, model: model,
      error: GitContractError(
        code: .remoteGitUnavailable, diagnosticCode: "git_execution_unavailable",
        retrySuitability: .retryAfterUserAction,
        message: "The captured remote Git connection is unavailable."))
  }

  func captureSource(for context: DiffPaneContext) -> GitRepositoryServiceBundle? {
    guard
      let bundle =
        ([focused[context.sourceWorkspaceTabID]].compactMap { $0 } + Array(captured.values))
        .first(where: {
          $0.repositoryID == context.repositoryID
            && ($0.receipt == nil
              || $0.receipt?.terminalTarget.paneContentID == context.sourcePaneContentID)
            && isCurrent($0)
        }), bundle.repositoryID == context.repositoryID,
      bundle.receipt == nil
        || bundle.receipt?.terminalTarget.paneContentID == context.sourcePaneContentID,
      isCurrent(bundle)
    else { return nil }
    return bundle
  }

  func commentBundle(for comment: ComposerSourceComment) -> GitRepositoryServiceBundle? {
    guard let context = comment.diffProvenance?.diffContext else { return nil }
    if let ownerFile = comment.location.ownerFile {
      guard context.repositoryID.endpoint == .local, ownerFile.rootPath == context.repoRoot else { return nil }
      return captureSource(for: context)
    }
    guard let target = comment.remoteTarget else { return nil }
    return ([focused[context.sourceWorkspaceTabID]].compactMap { $0 } + Array(captured.values)).first {
      $0.repositoryID == context.repositoryID && $0.receipt?.terminalTarget.paneContentID == target.paneContentID
        && isCurrent($0) && comment.matchesLiveRemoteTarget($0.receipt?.terminalTarget)
    }
  }

  func capturedBundle(for paneID: PaneContentID) -> GitRepositoryServiceBundle? { captured[paneID] }

  func retain(tabs: Set<WorkspaceTabID>, panes: Set<PaneContentID>) {
    if let target = repositoryStatuses.target,
      !tabs.contains(target.workspaceTabID) || !panes.contains(target.sourcePaneContentID)
        || !repositoryStatuses.isCurrent()
    {
      repositoryStatuses.stop()
    }
    focused = focused.filter { tabs.contains($0.key) }
    selected = selected.filter { tabs.contains($0.key) }
    discoveryRequests = discoveryRequests.filter {
      tabs.contains($0.key) && panes.contains($0.value.paneID)
    }
    discoveries = discoveries.filter {
      tabs.contains($0.key) && panes.contains($0.value.target.sourcePaneContentID)
    }
    sources = sources.filter { panes.contains($0.key) }
    capturedContexts = capturedContexts.filter { panes.contains($0.key) }
    commentRecoverySources = commentRecoverySources.filter { panes.contains($0.key) }
    activeCapturedPaneIDs.formIntersection(panes)
    captured = captured.filter {
      panes.contains($0.key)
        || $0.value.receipt.map { panes.contains($0.terminalTarget.paneContentID) } == true
    }
  }
}
