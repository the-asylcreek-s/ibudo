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
      canonicalRoot = try GitBranchLivePreflight.validatedRoot(repoRoot, endpoint: commandRunner.boundRepositoryID?.endpoint ?? .local)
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
          guard await authorization() else {
            let error = GitBranchLivePreflight.refusal(
              repoRoot: context.request.repoRoot,
              code: "git_branch_authorization_stale",
              message: "The authorized repository changed before Git could start.")
            if commandStarted {
              return GitOperationCompletion(
                refreshDomains: [.branch, .status, .history], commandStartedDisposition: .failed(error),
                commandStartObserved: true)
            }
            throw error
          }
          let result = await commandRunner.run(
            GitBranchCommandRequest.make(
              commandRunner: commandRunner,
              repoRoot: context.request.repoRoot,
              arguments: arguments,
              timeout: timeout,
              requestID: requestID
            ))
          let error: GitContractError?
          do {
            error = try Self.branchCommandFailure(
              result: result, intent: intent, arguments: arguments,
              repoRoot: context.request.repoRoot, diagnostics: diagnostics)
          } catch let failure as GitContractError where commandStarted {
            return GitOperationCompletion(
              refreshDomains: [.branch, .status, .history], commandStartedDisposition: .failed(failure),
              commandStartObserved: true)
          }
          if let error {
            return GitOperationCompletion(
              refreshDomains: [.branch, .status, .history],
              commandStartedDisposition: .failed(error),
              commandStartObserved: commandStarted || result.didStart, outcomeUncertain: result.outcomeUncertain)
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

private enum GitBranchCommandRequest {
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

private struct GitBranchLivePreflight: Sendable {
  static let invalidRootError = refusal(
    repoRoot: nil,
    code: "git_repo_root_invalid",
    message: "Git branch mutation requires an absolute repository root."
  )

  let commandRunner: any GitCommandRunning
  let repoRoot: String
  let requestID: GitRequestID
  let timeout: TimeInterval

  static func validatedRoot(_ root: String, endpoint: GitRepositoryEndpoint) throws -> String {
    guard !root.isEmpty, (root as NSString).isAbsolutePath else {
      throw invalidRootError
    }
    return GitRepositoryPath.normalizedRoot(root, endpoint: endpoint)
  }

  func commands(
    repositoryID: GitRepositoryID,
    intent: GitBranchMutationIntent
  ) async throws -> [[String]] {
    try await validateRepository(repositoryID)
    switch intent {
    case .switchLocal(let fullRefName):
      return [try await switchArguments(fullRefName: fullRefName)]
    case .switchAndFastForward(
      let fullRefName, let confirmedObjectID, let remoteName, let remoteFullRefName):
      return try await switchAndFastForwardArguments(
        fullRefName: fullRefName,
        confirmedObjectID: confirmedObjectID,
        remoteName: remoteName,
        remoteFullRefName: remoteFullRefName)
    case .create(let name):
      return [["switch", "-c", try await validateFreeName(name)]]
    case .checkoutRemote(let fullRefName, let localName):
      return [try await remoteArguments(fullRefName: fullRefName, localName: localName)]
    case .renameCurrent(let currentFullRefName, let newName):
      return [
        try await renameArguments(
          currentFullRefName: currentFullRefName,
          newName: newName
        )
      ]
    case .delete(let fullRefName, let confirmedObjectID):
      return [
        try await deleteArguments(
          fullRefName: fullRefName,
          confirmedObjectID: confirmedObjectID
        )
      ]
    case .deleteExact(let fullRefName, let confirmedObjectID):
      return [
        try await deleteExactArguments(
          fullRefName: fullRefName,
          confirmedObjectID: confirmedObjectID
        )
      ]
    }
  }

  private func validateRepository(_ repositoryID: GitRepositoryID) async throws {
    guard repositoryID == commandRunner.repositoryID(forRoot: repoRoot) else {
      throw Self.refusal(
        repoRoot: repoRoot,
        code: "git_branch_repository_mismatch",
        message: "The selected branch belongs to a different repository."
      )
    }
    let result = await run(["rev-parse", "--show-toplevel"])
    guard result.succeeded else {
      throw Self.readError(
        result,
        repoRoot: repoRoot,
        fallbackCode: "git_branch_repository_unavailable",
        fallbackMessage: "The selected repository is no longer available."
      )
    }
    let liveRoot = Self.lineTerminatedString(result.stdout)
    guard GitRepositoryPath.normalizedRoot(liveRoot, endpoint: repositoryID.endpoint)
      == GitRepositoryPath.normalizedRoot(repoRoot, endpoint: repositoryID.endpoint) else {
      throw Self.refusal(
        repoRoot: repoRoot,
        code: "git_branch_repository_changed",
        message: "The selected repository identity changed before Git could start."
      )
    }
  }

  private func switchArguments(fullRefName: String) async throws -> [String] {
    let localName = try localName(fullRefName)
    _ = try await objectID(fullRefName)
    guard try await currentFullRefName() != fullRefName else {
      throw Self.refusal(
        repoRoot: repoRoot,
        code: "git_branch_already_current",
        message: "The selected branch is already current."
      )
    }
    try await validateNotInOtherWorktree(fullRefName)
    return ["switch", "--no-guess", "--", localName]
  }

  private func switchAndFastForwardArguments(
    fullRefName: String,
    confirmedObjectID: GitObjectID,
    remoteName: String?,
    remoteFullRefName: String?
  ) async throws -> [[String]] {
    let localName = try localName(fullRefName)
    guard try await objectID(fullRefName) == confirmedObjectID.rawValue else {
      throw Self.refusal(
        repoRoot: repoRoot,
        code: "git_branch_fast_forward_target_changed",
        message: "The selected branch changed before it could be fast-forwarded."
      )
    }
    let remote = try await fastForwardRemote(
      localFullRefName: fullRefName,
      remoteName: remoteName,
      remoteFullRefName: remoteFullRefName)
    let current = try await currentFullRefName()
    if current != fullRefName {
      try await validateNotInOtherWorktree(fullRefName)
    }
    var commands: [[String]] = []
    if current != fullRefName {
      commands.append(["switch", "--no-guess", "--", localName])
    }
    commands.append(["fetch", "--no-tags", "--", remote.name, remote.fullRef])
    commands.append(["merge", "--ff-only", "FETCH_HEAD"])
    return commands
  }

  private func fastForwardRemote(
    localFullRefName: String,
    remoteName: String?,
    remoteFullRefName: String?
  ) async throws -> (name: String, fullRef: String) {
    if let remoteName, let remoteFullRefName {
      _ = try localName(remoteFullRefName)
      let configured = try await configuredRemoteNames()
      guard configured.contains(remoteName) else {
        throw Self.refusal(
          repoRoot: repoRoot,
          code: "git_branch_upstream_missing",
          message: "The selected branch's remote is no longer configured."
        )
      }
      return (remoteName, remoteFullRefName)
    }
    guard remoteName == nil, remoteFullRefName == nil,
      let upstream = try await branchEntry(localFullRefName).upstreamFullRefName,
      let identity = GitBranchParser.remoteIdentity(
        for: upstream,
        configuredRemoteNames: try await configuredRemoteNames())
    else {
      throw Self.refusal(
        repoRoot: repoRoot,
        code: "git_branch_upstream_missing",
        message: "The selected branch has no exact upstream to fast-forward from."
      )
    }
    return (identity.remoteName, "refs/heads/\(identity.localName)")
  }

  private func renameArguments(
    currentFullRefName: String,
    newName: String
  ) async throws -> [String] {
    _ = try localName(currentFullRefName)
    guard try await self.currentFullRefName() == currentFullRefName else {
      throw Self.refusal(
        repoRoot: repoRoot,
        code: "git_branch_current_changed",
        message: "The current branch changed before rename could start."
      )
    }
    _ = try await objectID(currentFullRefName)
    return ["branch", "--move", try await validateFreeName(newName)]
  }

  private func deleteArguments(
    fullRefName: String,
    confirmedObjectID: GitObjectID
  ) async throws -> [String] {
    let name = try localName(fullRefName)
    let liveObjectID = try await objectID(fullRefName)
    guard liveObjectID == confirmedObjectID.rawValue else {
      throw Self.refusal(
        repoRoot: repoRoot,
        code: "git_branch_delete_target_changed",
        message: "The confirmed branch changed before deletion could start."
      )
    }
    guard try await currentFullRefName() != fullRefName else {
      throw Self.refusal(
        repoRoot: repoRoot,
        code: "git_branch_delete_current",
        message: "The current branch cannot be deleted."
      )
    }
    try await validateNotInOtherWorktree(fullRefName)
    return ["branch", "-d", "--", name]
  }

  private func deleteExactArguments(
    fullRefName: String,
    confirmedObjectID: GitObjectID
  ) async throws -> [String] {
    _ = try await deleteArguments(
      fullRefName: fullRefName,
      confirmedObjectID: confirmedObjectID
    )
    return ["update-ref", "-d", fullRefName, confirmedObjectID.rawValue]
  }

  private func remoteArguments(fullRefName: String, localName: String) async throws -> [String] {
    let derivedName = try await remoteLocalName(fullRefName)
    _ = try await objectID(fullRefName)
    try await validateRemoteRefIsNotSymbolic(fullRefName)

    let localFullRefName = "refs/heads/\(localName)"
    if try await refExists(localFullRefName) {
      if localName == derivedName,
        try await upstreamFullRefName(localFullRefName) == fullRefName
      {
        return try await switchArguments(fullRefName: localFullRefName)
      }
      throw Self.nameError(
        repoRoot: repoRoot,
        code: "git_branch_name_collision",
        message: "A local branch with the submitted name already exists."
      )
    }
    let validatedName = try await validateFreeName(localName)
    return ["switch", "-c", validatedName, "--track=direct", fullRefName]
  }

  private func validateRemoteRefIsNotSymbolic(_ fullRefName: String) async throws {
    let result = await run(["symbolic-ref", "-q", fullRefName])
    if result.succeeded {
      throw Self.refusal(
        repoRoot: repoRoot,
        code: "git_branch_remote_symbolic",
        message: "A symbolic remote branch cannot be checked out."
      )
    }
    guard result.exitCode == 1, !result.outcomeUncertain, !result.timedOut, !result.cancelled else {
      throw Self.readError(
        result,
        repoRoot: repoRoot,
        fallbackCode: "git_branch_ref_validation_failed",
        fallbackMessage: "The selected remote branch could not be validated."
      )
    }
  }

  private func validateFreeName(_ name: String) async throws -> String {
    let validatedName = try await validateName(name)
    guard !(try await destinationCollisionExists(validatedName)) else {
      throw Self.nameError(
        repoRoot: repoRoot,
        code: "git_branch_name_collision",
        message: "A local branch with the submitted name already exists."
      )
    }
    return validatedName
  }

  private func validateName(_ name: String) async throws -> String {
    if name.isEmpty {
      throw Self.nameError(
        repoRoot: repoRoot,
        code: "git_branch_name_empty",
        message: "A branch name is required."
      )
    }
    if name.first?.isWhitespace == true {
      throw Self.nameError(
        repoRoot: repoRoot,
        code: "git_branch_name_leading_whitespace",
        message: "A branch name cannot begin with whitespace."
      )
    }
    if name.last?.isWhitespace == true {
      throw Self.nameError(
        repoRoot: repoRoot,
        code: "git_branch_name_trailing_whitespace",
        message: "A branch name cannot end with whitespace."
      )
    }
    let result = await run(["check-ref-format", "--branch", name])
    if !result.succeeded,
      result.cancelled || result.timedOut || result.exitCode == 127
        || Self.repositoryUnavailable(result)
    {
      throw Self.readError(
        result,
        repoRoot: repoRoot,
        fallbackCode: "git_branch_name_validation_failed",
        fallbackMessage: "The submitted branch name could not be validated."
      )
    }
    let authoritativeResult: GitBranchNameCheckResult
    if result.succeeded {
      authoritativeResult = .accepted(
        emittedName: Self.lineTerminatedString(result.stdout)
      )
    } else if result.didStart, result.exitCode != 127, !result.outcomeUncertain, !result.timedOut, !result.cancelled {
      authoritativeResult = .rejected
    } else {
      authoritativeResult = .failed
    }
    switch GitBranchPolicy.validateExplicitLocalName(
      name,
      authoritativeResult: authoritativeResult,
      existingFullRefs: []
    ) {
    case .valid(let validated):
      return validated
    case .empty:
      throw Self.nameError(
        repoRoot: repoRoot,
        code: "git_branch_name_empty",
        message: "A branch name is required."
      )
    case .leadingWhitespace:
      throw Self.nameError(
        repoRoot: repoRoot,
        code: "git_branch_name_leading_whitespace",
        message: "A branch name cannot begin with whitespace."
      )
    case .trailingWhitespace:
      throw Self.nameError(
        repoRoot: repoRoot,
        code: "git_branch_name_trailing_whitespace",
        message: "A branch name cannot end with whitespace."
      )
    case .shorthand:
      throw Self.nameError(
        repoRoot: repoRoot,
        code: "git_branch_name_shorthand",
        message: "Previous-checkout shorthand is not an explicit branch name."
      )
    case .invalidGitName:
      throw Self.nameError(
        repoRoot: repoRoot,
        code: "git_branch_name_invalid",
        message: "Git rejected the submitted branch name."
      )
    case .collision:
      throw Self.nameError(
        repoRoot: repoRoot,
        code: "git_branch_name_collision",
        message: "A local branch with the submitted name already exists."
      )
    case .validationFailed:
      throw Self.nameError(
        repoRoot: repoRoot,
        code: "git_branch_name_validation_failed",
        message: "The submitted branch name could not be validated."
      )
    }
  }

  private func objectID(_ fullRefName: String) async throws -> String {
    let result = await run(["show-ref", "--verify", "--hash", fullRefName])
    guard result.succeeded else {
      if Self.isMissingRef(result) {
        throw Self.refusal(
          repoRoot: repoRoot,
          code: "git_branch_ref_missing",
          message: "The selected branch no longer exists."
        )
      }
      throw Self.readError(
        result,
        repoRoot: repoRoot,
        fallbackCode: "git_branch_ref_validation_failed",
        fallbackMessage: "The selected branch could not be validated."
      )
    }
    return Self.lineTerminatedString(result.stdout)
  }

  private func refExists(_ fullRefName: String) async throws -> Bool {
    let result = await run(["show-ref", "--verify", "--hash", fullRefName])
    if result.succeeded { return true }
    if Self.isMissingRef(result) { return false }
    throw Self.readError(
      result,
      repoRoot: repoRoot,
      fallbackCode: "git_branch_ref_validation_failed",
      fallbackMessage: "Branch collision state could not be validated."
    )
  }

  private func destinationCollisionExists(_ name: String) async throws -> Bool {
    let fullRefName = "refs/heads/\(name)"
    if try await refExists(fullRefName) {
      return true
    }
    let components = name.split(separator: "/", omittingEmptySubsequences: false)
    if components.count > 1 {
      for boundary in 1..<components.count {
        let parentName = components.prefix(boundary).joined(separator: "/")
        if try await refExists("refs/heads/\(parentName)") {
          return true
        }
      }
    }
    return try await branchEntries(matching: fullRefName).contains {
      $0.fullRefName.hasPrefix("\(fullRefName)/")
    }
  }

  private func currentFullRefName() async throws -> String? {
    let result = await run(["symbolic-ref", "-q", "HEAD"])
    if result.succeeded {
      return Self.lineTerminatedString(result.stdout)
    }
    if result.exitCode == 1, !result.outcomeUncertain, !result.timedOut, !result.cancelled {
      return nil
    }
    throw Self.readError(
      result,
      repoRoot: repoRoot,
      fallbackCode: "git_branch_head_validation_failed",
      fallbackMessage: "Current branch state could not be validated."
    )
  }

  private func validateNotInOtherWorktree(_ fullRefName: String) async throws {
    let branch = try await branchEntry(fullRefName)
    guard let worktreePath = branch.checkedOutWorktreePath else {
      return
    }
    guard commandRunner.repositoryID(forRoot: worktreePath).root == repoRoot else {
      throw Self.refusal(
        repoRoot: repoRoot,
        code: "git_branch_other_worktree",
        message: "The selected branch is checked out in another worktree."
      )
    }
  }

  private func upstreamFullRefName(_ fullRefName: String) async throws -> String {
    try await branchEntry(fullRefName).upstreamFullRefName ?? ""
  }

  private func branchEntry(_ fullRefName: String) async throws -> GitBranchEntry {
    let entries = try await branchEntries(matching: fullRefName)
    guard let entry = entries.first(where: { $0.fullRefName == fullRefName }) else {
      throw Self.refusal(
        repoRoot: repoRoot,
        code: "git_branch_ref_missing",
        message: "The selected branch no longer exists."
      )
    }
    return entry
  }

  private func branchEntries(matching refPattern: String) async throws -> [GitBranchEntry] {
    let result = await run([
      "for-each-ref", "--format=\(GitParseFormat.branchForEachRefFormat)", refPattern,
    ])
    guard result.succeeded else {
      throw Self.readError(
        result,
        repoRoot: repoRoot,
        fallbackCode: "git_branch_ref_validation_failed",
        fallbackMessage: "The selected branch could not be validated."
      )
    }
    let entries: [GitBranchEntry]
    switch GitBranchParser.parseBranches(result.stdout, repoRoot: repoRoot) {
    case .success(let parsed):
      entries = parsed
    case .failure(let error):
      throw error
    }
    return entries
  }

  private func localName(_ fullRefName: String) throws -> String {
    let prefix = "refs/heads/"
    guard fullRefName.hasPrefix(prefix), fullRefName.count > prefix.count else {
      throw Self.refusal(
        repoRoot: repoRoot,
        code: "git_branch_ref_wrong_kind",
        message: "The selected ref is not a local branch."
      )
    }
    return String(fullRefName.dropFirst(prefix.count))
  }

  private func remoteLocalName(_ fullRefName: String) async throws -> String {
    guard
      let identity = GitBranchParser.remoteIdentity(
        for: fullRefName,
        configuredRemoteNames: try await configuredRemoteNames()
      )
    else {
      throw Self.refusal(
        repoRoot: repoRoot,
        code: "git_branch_remote_identity_ambiguous",
        message: "The selected remote-tracking branch has no exact configured remote identity."
      )
    }
    return identity.localName
  }

  private func configuredRemoteNames() async throws -> [String] {
    let result = await run(["remote"])
    guard result.succeeded else {
      throw Self.readError(
        result,
        repoRoot: repoRoot,
        fallbackCode: "git_branch_remote_identity_failed",
        fallbackMessage: "Configured remote identity could not be validated."
      )
    }
    guard let output = String(data: result.stdout, encoding: .utf8) else {
      throw Self.refusal(
        repoRoot: repoRoot,
        code: "git_branch_remote_identity_failed",
        message: "Configured remote identity could not be validated."
      )
    }
    return output.split(whereSeparator: \.isNewline).map(String.init)
  }

  private func run(_ arguments: [String]) async -> GitCommandResult {
    await commandRunner.run(
      GitBranchCommandRequest.make(
              commandRunner: commandRunner,
        repoRoot: repoRoot,
        arguments: arguments,
        timeout: timeout,
        requestID: requestID
      ))
  }

  static func readError(
    _ result: GitCommandResult,
    repoRoot: String,
    fallbackCode: String,
    fallbackMessage: String
  ) -> GitContractError {
    if result.cancelled {
      return refusal(
        repoRoot: repoRoot,
        errorCode: .cancelled,
        code: "git_branch_preflight_cancelled",
        message: "Branch mutation preflight was cancelled."
      )
    }
    if result.timedOut {
      return refusal(
        repoRoot: repoRoot,
        errorCode: .timeout,
        code: "git_branch_preflight_timeout",
        message: "Branch mutation preflight timed out."
      )
    }
    if result.exitCode == 127 {
      return refusal(
        repoRoot: repoRoot,
        errorCode: .gitUnavailable,
        code: "git_unavailable",
        message: "Local Git is unavailable."
      )
    }
    if repositoryUnavailable(result) {
      return refusal(
        repoRoot: repoRoot,
        errorCode: .repoUnavailable,
        code: "git_branch_repository_unavailable",
        message: "The selected repository is no longer available."
      )
    }
    return refusal(repoRoot: repoRoot, code: fallbackCode, message: fallbackMessage)
  }

  static func nameError(repoRoot: String, code: String, message: String) -> GitContractError {
    refusal(repoRoot: repoRoot, code: code, message: message)
  }

  static func refusal(
    repoRoot: String?,
    errorCode: GitErrorCode = .commandFailed,
    code: String,
    message: String
  ) -> GitContractError {
    GitContractError(
      code: errorCode,
      repoRoot: repoRoot,
      operationFamily: .branch,
      diagnosticCode: code,
      retrySuitability: .notRetryable,
      message: GitDiagnosticText.domainMessage(message),
      redactedCommandSummary: nil
    )
  }

  private static func lineTerminatedString(_ data: Data) -> String {
    var value = String(decoding: data, as: UTF8.self)
    if value.hasSuffix("\n") {
      value.removeLast()
      if value.hasSuffix("\r") {
        value.removeLast()
      }
    }
    return value
  }

  private static func isMissingRef(_ result: GitCommandResult) -> Bool {
    guard result.didStart, !result.outcomeUncertain, !result.timedOut, !result.cancelled else { return false }
    return result.exitCode == 1
      || (result.exitCode == 128
        && result.stderrPreview.lowercased().contains("not a valid ref"))
  }

  private static func repositoryUnavailable(_ result: GitCommandResult) -> Bool {
    let stderr = result.stderrPreview.lowercased()
    return stderr.contains("not a git repository") || stderr.contains("cannot change to")
  }
}
