import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

extension SSHRemoteCapabilityStore: GitRemoteTransporting {
  public func performGit(
    _ request: GitRemoteRequest, receipt: GitRemoteExecutionReceipt,
    input: Data, onStart: @escaping @Sendable () -> Void
  ) async throws -> GitRemoteResponse {
    let revision = remoteFilesContextRevision
    try validateGit(receipt, revision: revision)
    let (transport, channelRevision) = try await gitConnection()
    try validateGit(receipt, revision: revision)
    guard
      request.method != .discover
        || request.cwd == (receipt.repositoryRoot ?? receipt.terminalTarget.path)
    else {
      throw GitRemoteTransportError.staleContext
    }
    guard gitChannelRevision == channelRevision else { throw GitRemoteTransportError.staleContext }
    var request = request
    if request.method != .discover {
      if let root = receipt.repositoryRoot, root != request.root {
        throw GitRemoteTransportError.invalidRepository
      }
      guard let token = request.repository, let binding = gitRepositories[token],
        binding.binding.root == request.root, binding.receipt.hasSameConnection(as: receipt)
      else { throw GitRemoteTransportError.invalidRepository }
      if binding.channelRevision != channelRevision {
        guard request.githubContext == nil else { throw GitRemoteTransportError.staleContext }
        var discovery = GitRemoteRequest(method: .discover)
        discovery.cwd = receipt.repositoryRoot ?? receipt.terminalTarget.path
        let response = try await performGit(discovery, receipt: receipt, input: Data(), onStart: {})
        guard response.result.exitCode == 0,
          response.result.repositories?.contains(where: { $0.token == token }) == true,
          let renewed = gitRepositories[token], renewed.channelRevision == channelRevision,
          gitChannelRevision == channelRevision
        else { throw GitRemoteTransportError.invalidRepository }
        try validateGit(receipt, revision: revision)
        request.repository = renewed.binding.token
      } else {
        request.repository = binding.binding.token
      }
    }
    if let context = request.githubContext {
      guard let bound = githubContexts[context], bound.revision == channelRevision,
        bound.root == request.root,
        gitRepositories[bound.repository]?.binding.token == request.repository
      else { throw GitRemoteTransportError.staleContext }
    }
    let response: GitRemoteResponse
    do { response = try await transport.perform(request, input: input, onStart: onStart) } catch {
      if await transport.isClosed, gitChannelRevision == channelRevision { gitStart = nil }
      throw error
    }
    do { try validateGit(receipt, revision: revision) } catch {
      if response.result.didStart {
        throw GitRemoteTransportError.interrupted(didStart: true, dispatched: true)
      }
      throw GitRemoteTransportError.staleContext
    }
    guard request.method == .discover else { return response }
    gitRepositories = gitRepositories.filter {
      (try? validateGit($0.value.receipt, revision: revision)) != nil
    }
    var result = response.result
    result.repositories = result.repositories?.map { binding in
      let token =
        gitRepositories.first {
          $0.value.binding.root == binding.root && $0.value.receipt.hasSameConnection(as: receipt)
        }?.key ?? UUID().uuidString
      let boundReceipt = GitRemoteExecutionReceipt(
        endpoint: receipt.endpoint,
        terminalTarget: receipt.terminalTarget, repositoryRoot: binding.root)!
      gitRepositories[token] = (binding, boundReceipt, channelRevision)
      return GitRemoteRepositoryBinding(root: binding.root, token: token)
    }
    return GitRemoteResponse(result: result, stdout: response.stdout, stderr: response.stderr)
  }

  func gitConnection() async throws -> (SSHRemoteGitTransport, UInt64) {
    if let task = gitStart {
      let revision = gitChannelRevision
      let transport = try await task.value
      let closed = await transport.isClosed
      guard revision == gitChannelRevision else { throw GitRemoteTransportError.staleContext }
      if !closed { return (transport, revision) }
      gitStart = nil
    }
    guard let gitFactory else { throw GitRemoteTransportError.unavailable }
    gitChannelRevision &+= 1
    githubContexts.removeAll()
    let revision = gitChannelRevision
    let task = Task { try await gitFactory() }
    gitStart = task
    do {
      let transport = try await task.value
      guard revision == gitChannelRevision else { throw GitRemoteTransportError.staleContext }
      return (transport, revision)
    } catch {
      if revision == gitChannelRevision { gitStart = nil }
      throw GitRemoteTransportError.unavailable
    }
  }

  func validateGit(_ receipt: GitRemoteExecutionReceipt, revision: UInt64) throws {
    guard case .ssh(let identity) = receipt.endpoint,
      identity == launchIdentity, snapshot.state == .ready, !generation.isEnded,
      receipt.terminalTarget.paneContentID == paneContentID,
      receipt.terminalTarget.remoteConnectionGeneration == generation,
      receipt.terminalTarget.remoteCapabilitySessionID == snapshot.sessionID
    else { throw GitRemoteTransportError.staleContext }
    // Bound repositories outlive the shell directory used to discover them.
    if receipt.repositoryRoot != nil { return }
    guard let path = receipt.terminalTarget.path, remoteFilesContextRevision == revision,
      SSHRemoteFilesContextValidation.accepts(
        target: receipt.terminalTarget, root: path, processGeneration: processGeneration,
        launchIdentity: identity, cwd: remoteCWDSnapshot, tools: remoteToolBridge?.snapshot)
    else { throw GitRemoteTransportError.staleContext }
  }

  func endGit() async {
    let task = gitStart
    gitStart = nil
    gitChannelRevision &+= 1
    gitRepositories.removeAll()
    githubContexts.removeAll()
    task?.cancel()
    if let transport = try? await task?.value { await transport.end() }
  }
}

public protocol SSHRemoteGitRuntimeManaging: Sendable {
  func gitTransport(
    receipt: GitRemoteExecutionReceipt, processGeneration: SSHProcessGeneration
  ) throws -> any GitRemoteTransporting
}

extension SSHRemoteCapabilityRuntimeCoordinator: SSHRemoteGitRuntimeManaging {
  public func gitTransport(
    receipt: GitRemoteExecutionReceipt, processGeneration: SSHProcessGeneration
  ) throws -> any GitRemoteTransporting {
    guard case .ssh(let identity) = receipt.endpoint else {
      throw GitRemoteTransportError.unavailable
    }
    return try remoteFilesStore(
      target: receipt.terminalTarget, processGeneration: processGeneration, launchIdentity: identity
    )
  }
}

extension TerminalRuntimeRegistry {
  public func bindManagedSSHGitTransport(
    _ factory:
      @escaping @MainActor (ServerSSHConnectionResource, String, GitRemoteExecutionReceipt) throws
      -> any GitRemoteTransporting
  ) {
    managedSSHGitTransport = factory
  }

  public func captureGitExecution(
    context: ResolvedTerminalContextSnapshot
  ) throws -> (GitRemoteExecutionReceipt, any GitRemoteTransporting, @MainActor () -> Bool) {
    try captureGitExecution(target: context.contextTarget)
  }

  public func captureGitExecution(
    target: TerminalContextTarget
  ) throws -> (GitRemoteExecutionReceipt, any GitRemoteTransporting, @MainActor () -> Bool) {
    let source = try captureRemoteResourceSource(target: target, root: target.path ?? "/")
    guard let binding = sshRemoteCWDBindings[target.paneContentID],
      let receipt = GitRemoteExecutionReceipt(
        endpoint: .ssh(binding.launchIdentity), terminalTarget: target)
    else { throw GitRemoteTransportError.unavailable }
    let transport: any GitRemoteTransporting
    if let resource = binding.managedResource {
      guard let factory = managedSSHGitTransport, let sessionID = target.remoteCapabilitySessionID
      else {
        throw GitRemoteTransportError.unavailable
      }
      transport = try factory(resource, sessionID, receipt)
    } else {
      guard let runtime = sshRemoteCapabilityRuntime as? any SSHRemoteGitRuntimeManaging else {
        throw GitRemoteTransportError.unavailable
      }
      transport = try runtime.gitTransport(
        receipt: receipt, processGeneration: binding.processGeneration)
    }
    return (
      receipt, transport, { [weak self] in self?.isCurrentRemotePreviewSource(source) == true }
    )
  }
}
