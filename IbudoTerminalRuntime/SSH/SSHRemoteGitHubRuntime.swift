import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

extension SSHRemoteCapabilityStore: GitHubRemoteTransporting {
  public func supportsGitHub(receipt: GitRemoteExecutionReceipt) async -> Bool {
    do {
      let revision = remoteFilesContextRevision
      try validateGit(receipt, revision: revision)
      let (transport, channel) = try await gitConnection()
      try validateGit(receipt, revision: revision)
      let supported = await transport.supportsGitHub
      return channel == gitChannelRevision && supported
    } catch { return false }
  }

  public func performGitHub(
    _ request: GitHubRemoteRequest, receipt: GitRemoteExecutionReceipt, input: Data
  ) async throws -> GitHubRemoteResponse {
    let revision = remoteFilesContextRevision
    try validateGit(receipt, revision: revision)
    let (transport, channel) = try await gitConnection()
    try validateGit(receipt, revision: revision)
    guard channel == gitChannelRevision, await transport.supportsGitHub,
      let token = request.repository, let binding = gitRepositories[token],
      binding.channelRevision == channel, binding.binding.root == request.root,
      binding.receipt.hasSameConnection(as: receipt),
      receipt.repositoryRoot == nil || receipt.repositoryRoot == request.root
    else { throw GitRemoteTransportError.staleContext }
    if request.method != .begin {
      guard let context = request.context, let bound = githubContexts[context],
        bound.repository == token, bound.root == request.root, bound.revision == channel
      else { throw GitRemoteTransportError.staleContext }
    }
    var wire = request
    wire.repository = binding.binding.token
    let response: GitHubRemoteResponse
    do { response = try await transport.performGitHub(wire, input: input) } catch {
      if await transport.isClosed, gitChannelRevision == channel { gitStart = nil }
      throw error
    }
    do {
      try validateGit(receipt, revision: revision)
      guard gitChannelRevision == channel else { throw GitRemoteTransportError.staleContext }
    } catch { throw GitRemoteTransportError.interrupted(didStart: false, dispatched: true) }
    if request.method == .begin, let context = response.result.context {
      githubContexts[context] = (token, binding.binding.root, channel)
    } else if request.method == .end, let context = request.context {
      githubContexts[context] = nil
    }
    return response
  }
}
