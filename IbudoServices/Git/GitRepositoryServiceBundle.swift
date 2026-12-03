import Foundation
import IbudoCore

public struct GitBoundCommandRunner: GitCommandRunning {
  public let boundRepositoryID: GitRepositoryID?
  private let runner: any GitCommandRunning

  public init(repositoryID: GitRepositoryID, runner: any GitCommandRunning) {
    self.boundRepositoryID = repositoryID
    self.runner = runner
  }

  public func run(_ request: GitCommandRequest) async -> GitCommandResult {
    await run(request, onStart: {})
  }

  public func run(
    _ request: GitCommandRequest, onStart: @escaping @Sendable () -> Void
  ) async -> GitCommandResult {
    guard request.repositoryID == boundRepositoryID else {
      return GitCommandResult(
        stdout: Data(), stderr: Data(), exitCode: 126, commandSummary: "git", didStart: false)
    }
    return await runner.run(request, onStart: onStart)
  }
}

public final class GitRepositoryServiceBundle: Sendable {
  public let repositoryID: GitRepositoryID
  public let receipt: GitRemoteExecutionReceipt?
  public let serverBinding: ServerGitRepositoryBinding?
  public let commandRunner: any GitCommandRunning
  public let files: any GitRepositoryFiles
  public let refresh: GitRepositoryRefreshService
  public let mutation: GitRepositoryMutationService
  public let stash: GitStashMutationService
  public let workingTreeDiff: GitWorkingTreeDiffService
  public let imagePreview: GitImagePreviewReader
  public let capturedDiff: GitCapturedDiffService
  public let conflicts: GitConflictResolutionService
  public let remoteSyncAuthority: GitRemoteSyncAuthorityService
  public let remoteSync: GitRemoteSyncService

  public convenience init(
    localRepositoryID: GitRepositoryID,
    repositoryStore: GitRepositoryStore,
    operationQueue: GitOperationQueue,
    commandRunner: any GitCommandRunning = GitProcessCommandRunner(),
    diagnostics: GitDiagnostics? = nil,
    contextGeneration: @escaping GitRemoteSyncService.ContextGeneration,
    executionContextMatches: GitRemoteSyncService.ExecutionContextMatches? = nil
  ) throws {
    guard localRepositoryID.endpoint == .local else {
      throw GitRemoteTransportError.invalidRepository
    }
    let runner = GitBoundCommandRunner(repositoryID: localRepositoryID, runner: commandRunner)
    self.init(
      repositoryID: localRepositoryID, receipt: nil, runner: runner,
      files: GitLocalRepositoryFiles(commandRunner: runner), repositoryStore: repositoryStore,
      operationQueue: operationQueue, diagnostics: diagnostics,
      contextGeneration: contextGeneration, executionContextMatches: executionContextMatches)
  }

  public convenience init(
    repositoryID: GitRepositoryID,
    receipt: GitRemoteExecutionReceipt,
    binding: GitRemoteRepositoryBinding,
    transport: any GitRemoteTransporting,
    repositoryStore: GitRepositoryStore,
    operationQueue: GitOperationQueue,
    diagnostics: GitDiagnostics? = nil,
    contextGeneration: @escaping GitRemoteSyncService.ContextGeneration,
    executionContextMatches: GitRemoteSyncService.ExecutionContextMatches? = nil
  ) throws {
    guard repositoryID == GitRepositoryID(root: binding.root, endpoint: receipt.endpoint),
      let receipt = GitRemoteExecutionReceipt(
        endpoint: receipt.endpoint,
        terminalTarget: receipt.terminalTarget, repositoryRoot: repositoryID.root)
    else { throw GitRemoteTransportError.invalidRepository }
    self.init(
      repositoryID: repositoryID, receipt: receipt,
      runner: GitRemoteCommandRunner(transport: transport, receipt: receipt, binding: binding),
      files: GitRemoteRepositoryFiles(receipt: receipt, binding: binding, transport: transport),
      repositoryStore: repositoryStore, operationQueue: operationQueue, diagnostics: diagnostics,
      contextGeneration: contextGeneration, executionContextMatches: executionContextMatches)
  }

  public convenience init(
    server: ServerGitService, binding: ServerGitRepositoryBinding,
    repositoryStore: GitRepositoryStore, operationQueue: GitOperationQueue,
    diagnostics: GitDiagnostics? = nil,
    contextGeneration: @escaping GitRemoteSyncService.ContextGeneration,
    executionContextMatches: GitRemoteSyncService.ExecutionContextMatches? = nil
  ) {
    self.init(
      repositoryID: binding.repositoryID, receipt: nil, serverBinding: binding,
      runner: GitRemoteCommandRunner(server: server, binding: binding),
      files: GitRemoteRepositoryFiles(server: server, binding: binding),
      repositoryStore: repositoryStore, operationQueue: operationQueue, diagnostics: diagnostics,
      contextGeneration: contextGeneration, executionContextMatches: executionContextMatches)
  }

  private init(
    repositoryID: GitRepositoryID, receipt: GitRemoteExecutionReceipt?,
    serverBinding: ServerGitRepositoryBinding? = nil,
    runner: any GitCommandRunning, files: any GitRepositoryFiles,
    repositoryStore: GitRepositoryStore, operationQueue: GitOperationQueue,
    diagnostics: GitDiagnostics?,
    contextGeneration: @escaping GitRemoteSyncService.ContextGeneration,
    executionContextMatches: GitRemoteSyncService.ExecutionContextMatches?
  ) {
    self.repositoryID = repositoryID
    self.receipt = receipt
    self.serverBinding = serverBinding
    self.commandRunner = runner
    self.files = files
    refresh = GitRepositoryRefreshService(
      repositoryStore: repositoryStore, commandRunner: runner, diagnostics: diagnostics)
    mutation = GitRepositoryMutationService(
      commandRunner: runner, operationQueue: operationQueue, diagnostics: diagnostics)
    stash = GitStashMutationService(
      commandRunner: runner, operationQueue: operationQueue, diagnostics: diagnostics)
    workingTreeDiff = GitWorkingTreeDiffService(
      commandRunner: runner, untrackedLoader: GitUntrackedDiffLoader(files: files))
    imagePreview = GitImagePreviewReader(commandRunner: runner, files: files)
    capturedDiff = GitCapturedDiffService(commandRunner: runner, files: files)
    conflicts = GitConflictResolutionService(
      repositoryID: repositoryID, commandRunner: runner,
      files: files, operationQueue: operationQueue)
    let authority = GitRemoteSyncAuthorityService(commandRunner: runner, files: files)
    remoteSyncAuthority = authority
    remoteSync = GitRemoteSyncService(
      commandRunner: runner, operationQueue: operationQueue, authorityAcquirer: authority,
      contextGeneration: contextGeneration, executionContextMatches: executionContextMatches)
  }
}
