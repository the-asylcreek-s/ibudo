import Foundation
import IbudoCore

extension GitRepositoryMutationService {
  public func switchBranch(
    repoRoot: String,
    target: GitLocalBranchTarget,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil,
    authorization: @escaping @Sendable () async -> Bool = { true }
  ) async -> GitBranchMutationResult {
    await performBranchMutation(
      repoRoot: repoRoot,
      repositoryID: target.repositoryID,
      intent: .switchLocal(target.fullRefName),
      operationID: operationID,
      requestID: requestID,
      authorization: authorization
    )
  }

  public func switchAndFastForwardBranch(
    repoRoot: String,
    target: GitLocalBranchFastForwardTarget,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil,
    authorization: @escaping @Sendable () async -> Bool = { true }
  ) async -> GitBranchMutationResult {
    await performBranchMutation(
      repoRoot: repoRoot,
      repositoryID: target.repositoryID,
      intent: .switchAndFastForward(
        fullRefName: target.fullRefName,
        confirmedObjectID: target.objectID,
        remoteName: target.remoteName,
        remoteFullRefName: target.remoteFullRefName
      ),
      operationID: operationID,
      requestID: requestID,
      authorization: authorization
    )
  }

  /// Moves a local branch to its already-fetched upstream. Never contacts a remote.
  public func fastForwardBranch(
    repoRoot: String,
    target: GitLocalBranchTarget,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil,
    authorization: @escaping @Sendable () async -> Bool = { true }
  ) async -> GitBranchMutationResult {
    await performBranchMutation(
      repoRoot: repoRoot,
      repositoryID: target.repositoryID,
      intent: .fastForward(target.fullRefName),
      operationID: operationID,
      requestID: requestID,
      authorization: authorization
    )
  }

  public func setBranchUpstream(
    repoRoot: String,
    target: GitSetBranchUpstreamTarget,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil,
    authorization: @escaping @Sendable () async -> Bool = { true }
  ) async -> GitBranchMutationResult {
    await performBranchMutation(
      repoRoot: repoRoot,
      repositoryID: target.repositoryID,
      intent: .setUpstream(
        fullRefName: target.fullRefName, upstreamFullRefName: target.upstreamFullRefName),
      operationID: operationID,
      requestID: requestID,
      authorization: authorization
    )
  }

  public func unsetBranchUpstream(
    repoRoot: String,
    target: GitLocalBranchTarget,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil,
    authorization: @escaping @Sendable () async -> Bool = { true }
  ) async -> GitBranchMutationResult {
    await performBranchMutation(
      repoRoot: repoRoot,
      repositoryID: target.repositoryID,
      intent: .unsetUpstream(target.fullRefName),
      operationID: operationID,
      requestID: requestID,
      authorization: authorization
    )
  }

  public func createBranch(
    repoRoot: String,
    target: GitCreateBranchTarget,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil,
    authorization: @escaping @Sendable () async -> Bool = { true }
  ) async -> GitBranchMutationResult {
    await performBranchMutation(
      repoRoot: repoRoot,
      repositoryID: target.repositoryID,
      intent: .create(target.name),
      operationID: operationID,
      requestID: requestID,
      authorization: authorization
    )
  }

  public func checkoutRemoteBranch(
    repoRoot: String,
    target: GitRemoteBranchCheckoutTarget,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil,
    authorization: @escaping @Sendable () async -> Bool = { true }
  ) async -> GitBranchMutationResult {
    await performBranchMutation(
      repoRoot: repoRoot,
      repositoryID: target.repositoryID,
      intent: .checkoutRemote(
        fullRefName: target.remoteFullRefName,
        localName: target.localName
      ),
      operationID: operationID,
      requestID: requestID,
      authorization: authorization
    )
  }

  public func renameCurrentBranch(
    repoRoot: String,
    target: GitRenameCurrentBranchTarget,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil,
    authorization: @escaping @Sendable () async -> Bool = { true }
  ) async -> GitBranchMutationResult {
    await performBranchMutation(
      repoRoot: repoRoot,
      repositoryID: target.repositoryID,
      intent: .renameCurrent(
        currentFullRefName: target.currentFullRefName,
        newName: target.newName
      ),
      operationID: operationID,
      requestID: requestID,
      authorization: authorization
    )
  }

  public func deleteBranch(
    repoRoot: String,
    target: GitLocalBranchDeleteTarget,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil,
    authorization: @escaping @Sendable () async -> Bool = { true }
  ) async -> GitBranchMutationResult {
    await performBranchMutation(
      repoRoot: repoRoot,
      repositoryID: target.repositoryID,
      intent: .delete(
        fullRefName: target.fullRefName,
        confirmedObjectID: target.objectID
      ),
      operationID: operationID,
      requestID: requestID,
      authorization: authorization
    )
  }

  public func deleteExactBranch(
    repoRoot: String,
    target: GitLocalBranchDeleteTarget,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil,
    authorization: @escaping @Sendable () async -> Bool = { true }
  ) async -> GitBranchMutationResult {
    await performBranchMutation(
      repoRoot: repoRoot,
      repositoryID: target.repositoryID,
      intent: .deleteExact(
        fullRefName: target.fullRefName,
        confirmedObjectID: target.objectID
      ),
      operationID: operationID,
      requestID: requestID,
      authorization: authorization
    )
  }

  private func performBranchMutation(
    repoRoot: String,
    repositoryID: GitRepositoryID,
    intent: GitBranchMutationIntent,
    operationID: GitOperationID,
    requestID: GitRequestID?,
    authorization: @escaping @Sendable () async -> Bool
  ) async -> GitBranchMutationResult {
    let canonicalRoot: String
    do {
      canonicalRoot = try GitBranchLivePreflight.validatedRoot(repoRoot, runner: commandRunner)
    } catch let error as GitContractError {
      return .refused(error)
    } catch {
      return .refused(GitBranchLivePreflight.invalidRootError)
    }
    let requestID = requestID ?? GitRequestID(operationID.rawValue)
    let operationRequest = GitOperationRequest(
      operationID: operationID,
      family: .branch,
      repoRoot: canonicalRoot,
      repositoryID: commandRunner.repositoryID(forRoot: canonicalRoot),
      requestID: requestID,
      retrySuitability: .notRetryable
    )

    do {
      let completion = try await operationQueue.enqueue(operationRequest) {
        [commandRunner, diagnostics, timeout] context in
        guard await authorization() else {
          throw GitBranchLivePreflight.refusal(
            repoRoot: context.request.repoRoot,
            code: "git_branch_authorization_stale",
            message: "The authorized repository changed before Git could start."
          )
        }
        let preflight = GitBranchLivePreflight(
          commandRunner: commandRunner,
          repoRoot: context.request.repoRoot,
          requestID: requestID,
          timeout: timeout
        )
        let commands = try await preflight.commands(
          repositoryID: repositoryID,
          intent: intent
        )
        var commandStarted = false
        for arguments in commands {
          let command = GitBranchCommandRequest.make(
            commandRunner: commandRunner,
            repoRoot: context.request.repoRoot,
            arguments: arguments,
            timeout: timeout,
            requestID: requestID
          )
          if commandStarted, case .checkoutRemote = intent {
            // The branch is checked out. Tracking it is best effort, because a single-branch clone
            // cannot. `switch --track` would fail there with the new files staged on the old branch.
            _ = await commandRunner.run(command)
            break
          }
          guard await authorization() else {
            let error = GitBranchLivePreflight.refusal(
              repoRoot: context.request.repoRoot,
              code: "git_branch_authorization_stale",
              message: "The authorized repository changed before Git could start.")
            if commandStarted {
              return GitOperationCompletion(
                refreshDomains: [.branch, .status, .history],
                commandStartedDisposition: .failed(error),
                commandStartObserved: true)
            }
            throw error
          }
          let result = await commandRunner.run(command)
          let error: GitContractError?
          do {
            error = try Self.branchCommandFailure(
              result: result, intent: intent, arguments: arguments,
              repoRoot: context.request.repoRoot, diagnostics: diagnostics)
          } catch let failure as GitContractError where commandStarted {
            return GitOperationCompletion(
              refreshDomains: [.branch, .status, .history],
              commandStartedDisposition: .failed(failure),
              commandStartObserved: true)
          }
          if let error {
            return GitOperationCompletion(
              refreshDomains: [.branch, .status, .history],
              commandStartedDisposition: .failed(error),
              commandStartObserved: commandStarted || result.didStart,
              outcomeUncertain: result.outcomeUncertain)
          }
          commandStarted = commandStarted || result.didStart
        }
        return GitOperationCompletion(
          refreshDomains: [.branch, .status, .history],
          commandStartedDisposition: .succeeded)
      }
      guard let disposition = completion.commandStartedDisposition else {
        return .refused(
          GitBranchLivePreflight.refusal(
            repoRoot: canonicalRoot,
            code: "git_branch_command_not_started",
            message: "The branch command did not start."
          ))
      }
      if completion.outcomeUncertain, completion.commandStartObserved == false {
        return .possiblyDispatched(disposition, refreshDomains: completion.refreshDomains)
      }
      return .commandStarted(disposition, refreshDomains: completion.refreshDomains)
    } catch let error as GitContractError {
      return .refused(error)
    } catch {
      return .refused(
        GitBranchLivePreflight.refusal(
          repoRoot: canonicalRoot,
          code: "git_branch_preflight_failed",
          message: "Branch mutation preflight failed."
        ))
    }
  }

  private static func branchCommandFailure(
    result: GitCommandResult,
    intent: GitBranchMutationIntent,
    arguments: [String],
    repoRoot: String,
    diagnostics: GitDiagnostics?
  ) throws -> GitContractError? {
    guard result.didStart || result.outcomeUncertain else {
      let error = GitBranchCommandErrorClassifier.error(
        result,
        intent: intent,
        arguments: arguments,
        repoRoot: repoRoot
      )
      diagnostics?.recordCommandFailure(error)
      throw error
    }
    guard !result.succeeded else { return nil }
    let error = GitBranchCommandErrorClassifier.error(
      result,
      intent: intent,
      arguments: arguments,
      repoRoot: repoRoot
    )
    diagnostics?.recordCommandFailure(error)
    return error
  }
}

enum GitBranchMutationIntent: Sendable {
  case switchLocal(String)
  case switchAndFastForward(
    fullRefName: String, confirmedObjectID: GitObjectID,
    remoteName: String?, remoteFullRefName: String?
  )
  case fastForward(String)
  case setUpstream(fullRefName: String, upstreamFullRefName: String)
  case unsetUpstream(String)
  case create(String)
  case checkoutRemote(fullRefName: String, localName: String)
  case renameCurrent(currentFullRefName: String, newName: String)
  case delete(fullRefName: String, confirmedObjectID: GitObjectID)
  case deleteExact(fullRefName: String, confirmedObjectID: GitObjectID)

  var actionCode: String {
    switch self {
    case .switchLocal:
      "switch"
    case .switchAndFastForward:
      "fast_forward"
    case .fastForward:
      "fast_forward"
    case .setUpstream:
      "set_upstream"
    case .unsetUpstream:
      "unset_upstream"
    case .create:
      "create"
    case .checkoutRemote:
      "checkout_remote"
    case .renameCurrent:
      "rename"
    case .delete, .deleteExact:
      "delete"
    }
  }
}

enum GitBranchCommandRequest {
  static func make(
    commandRunner: any GitCommandRunning,
    repoRoot: String,
    arguments: [String],
    timeout: TimeInterval,
    requestID: GitRequestID
  ) -> GitCommandRequest {
    GitCommandRequest(
      repoRoot: repoRoot,
      repositoryID: commandRunner.repositoryID(forRoot: repoRoot),
      arguments: arguments,
      environmentOverrides: [
        "GIT_NO_LAZY_FETCH": "1",
        "GIT_TERMINAL_PROMPT": "0",
        "LC_ALL": "C",
      ],
      timeout: timeout,
      requestID: requestID
    )
  }
}
