import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

public enum SSHCapabilityLaunchResolverError: Error, Sendable, Equatable {
  case configEvaluationUnavailable
  case generationAlreadyResolved
  case generationIdentityMismatch
  case generationEnded
}

public enum SSHCapabilitySpawnAuthorizationError: Error, Sendable, Equatable {
  case alreadyConsumed
}

final class SSHCapabilitySpawnAuthorization: @unchecked Sendable {
  private let eligibility: SSHCapabilityGenerationEligibility
  private let lock = NSLock()
  private var consumed = false

  init(
    eligibility: SSHCapabilityGenerationEligibility = SSHCapabilityGenerationEligibility()
  ) {
    self.eligibility = eligibility
  }

  func consume() throws {
    lock.lock()
    guard !consumed else {
      lock.unlock()
      throw SSHCapabilitySpawnAuthorizationError.alreadyConsumed
    }
    consumed = true
    lock.unlock()
    try eligibility.ensureEligible()
  }
}

final class SSHCapabilityGenerationEligibility: @unchecked Sendable {
  struct Binding: Sendable, Equatable {
    let launchIdentity: SSHPaneLaunchIdentity
    let capturedEnvironment: [String: String]
  }

  private enum State {
    case resolving
    case resolved
    case failed(SSHCapabilityLaunchResolverError)
    case ended
  }

  private let condition = NSCondition()
  private let binding: Binding?
  private var state: State

  init() {
    binding = nil
    state = .resolved
  }

  init(binding: Binding) {
    self.binding = binding
    state = .resolving
  }

  func rejectRepeatedResolution(binding: Binding) throws {
    condition.lock()
    if case .resolving = state, self.binding != binding {
      condition.unlock()
      throw SSHCapabilityLaunchResolverError.generationIdentityMismatch
    }
    while case .resolving = state { condition.wait() }
    let error: SSHCapabilityLaunchResolverError
    switch state {
    case .resolved:
      error = .generationAlreadyResolved
    case .failed(let refusal):
      error = refusal
    case .ended:
      error = .generationEnded
    case .resolving:
      preconditionFailure()
    }
    condition.unlock()
    throw error
  }

  func finishResolution() throws {
    condition.lock()
    let error: SSHCapabilityLaunchResolverError?
    switch state {
    case .resolving:
      state = .resolved
      error = nil
    case .resolved:
      error = .generationAlreadyResolved
    case .failed(let refusal):
      error = refusal
    case .ended:
      error = .generationEnded
    }
    condition.broadcast()
    condition.unlock()
    if let error { throw error }
  }

  func failResolution(_ refusal: SSHCapabilityLaunchResolverError) {
    condition.lock()
    if case .resolving = state { state = .failed(refusal) }
    condition.broadcast()
    condition.unlock()
  }

  func end() {
    condition.lock()
    state = .ended
    condition.broadcast()
    condition.unlock()
  }

  func ensureEligible() throws {
    condition.lock()
    defer { condition.unlock() }
    if case .failed(let refusal) = state { throw refusal }
    if case .ended = state { throw SSHCapabilityLaunchResolverError.generationEnded }
  }
}

private final class SSHCapabilityGenerationOwner: @unchecked Sendable {
  private struct Key: Hashable {
    let paneContentID: PaneContentID
    let generation: SSHCapabilityConnectionGeneration
  }

  private let lock = NSLock()
  private var entries: [Key: SSHCapabilityGenerationEligibility] = [:]

  func begin(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    binding: SSHCapabilityGenerationEligibility.Binding
  ) throws -> SSHCapabilityGenerationEligibility {
    let key = Key(paneContentID: paneContentID, generation: generation)
    let result: (SSHCapabilityGenerationEligibility, Bool) = try lock.withLock {
      guard !generation.isEnded else { throw SSHCapabilityLaunchResolverError.generationEnded }
      if let existing = entries[key] { return (existing, false) }
      let created = SSHCapabilityGenerationEligibility(binding: binding)
      entries[key] = created
      return (created, true)
    }
    if !result.1 { try result.0.rejectRepeatedResolution(binding: binding) }
    return result.0
  }

  func end(paneContentID: PaneContentID, generation: SSHCapabilityConnectionGeneration) {
    let key = Key(paneContentID: paneContentID, generation: generation)
    lock.withLock {
      guard let eligibility = entries[key] else { return }
      generation.markEnded()
      eligibility.end()
      entries.removeValue(forKey: key)
    }
  }

  #if DEBUG
    var count: Int { lock.withLock { entries.count } }
  #endif
}

public final class SSHCapabilityPreparedDestination: @unchecked Sendable {
  let executablePath: String
  let arguments: [String]
  let environment: [String: String]
  let identity: SSHCapabilityProcessIdentity
  let deadline: Duration
  let stdoutLimit: Int
  let stderrLimit: Int
  let authorization: SSHCapabilitySpawnAuthorization

  init(
    executablePath: String,
    arguments: [String],
    environment: [String: String],
    identity: SSHCapabilityProcessIdentity,
    deadline: Duration,
    stdoutLimit: Int,
    stderrLimit: Int,
    authorization: SSHCapabilitySpawnAuthorization
  ) {
    self.executablePath = executablePath
    self.arguments = arguments
    self.environment = environment
    self.identity = identity
    self.deadline = deadline
    self.stdoutLimit = stdoutLimit
    self.stderrLimit = stderrLimit
    self.authorization = authorization
  }

  func reusing(_ connection: SSHOwnedConnection?) -> SSHCapabilityPreparedDestination {
    guard let connection else { return self }
    return SSHCapabilityPreparedDestination(
      executablePath: executablePath, arguments: connection.slaveArguments(arguments),
      environment: environment, identity: identity, deadline: deadline,
      stdoutLimit: stdoutLimit, stderrLimit: stderrLimit, authorization: authorization)
  }

  func appendingRemoteCommand(_ command: SSHRemoteHelperShellCommand)
    -> SSHCapabilityPreparedDestination
  {
    SSHCapabilityPreparedDestination(
      executablePath: executablePath,
      arguments: arguments + [command.text],
      environment: environment,
      identity: identity,
      deadline: deadline,
      stdoutLimit: stdoutLimit,
      stderrLimit: stderrLimit,
      authorization: authorization
    )
  }

}

public final class SSHCapabilityResolvedContract: @unchecked Sendable {
  public let launch: ResolvedSSHCapabilityLaunch
  public let environment: [String: String]

  private let argvBuilder: SSHCapabilityArgvBuilder
  private let eligibility: SSHCapabilityGenerationEligibility

  fileprivate init(
    launch: ResolvedSSHCapabilityLaunch,
    environment: [String: String],
    argvBuilder: SSHCapabilityArgvBuilder,
    eligibility: SSHCapabilityGenerationEligibility
  ) {
    self.launch = launch
    self.environment = environment
    self.argvBuilder = argvBuilder
    self.eligibility = eligibility
  }

  public func prepareDestination(
    commandKind: SSHCapabilityDestinationCommandKind
  ) throws -> SSHCapabilityPreparedDestination {
    try eligibility.ensureEligible()
    let destination = try argvBuilder.buildDestinationArgv(for: launch, commandKind: commandKind)
    let identity = SSHCapabilityProcessIdentity(
      paneContentID: launch.paneContentID,
      generation: launch.connectionGeneration,
      role: commandKind.role
    )
    return SSHCapabilityPreparedDestination(
      executablePath: argvBuilder.executablePath,
      arguments: destination.arguments,
      environment: environment,
      identity: identity,
      deadline: SSHCapabilityProcessDeadline.value(for: commandKind.role),
      stdoutLimit: 64 * 1024,
      stderrLimit: 64 * 1024,
      authorization: SSHCapabilitySpawnAuthorization(
        eligibility: eligibility
      )
    )
  }

}

public struct SSHCapabilityLaunchResolver: Sendable {
  private let argvBuilder: SSHCapabilityArgvBuilder
  private let generationOwner: SSHCapabilityGenerationOwner

  public init(
    argvBuilder: SSHCapabilityArgvBuilder = SSHCapabilityArgvBuilder()
  ) {
    self.argvBuilder = argvBuilder
    generationOwner = SSHCapabilityGenerationOwner()
  }

  public func endGeneration(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) {
    generationOwner.end(paneContentID: paneContentID, generation: generation)
  }

  #if DEBUG
    var ownedGenerationCountForTesting: Int { generationOwner.count }
  #endif

  public func resolve(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    launchIdentity: SSHPaneLaunchIdentity,
    capturedEnvironment: [String: String]
  ) async throws -> SSHCapabilityResolvedContract {
    let eligibility = try generationOwner.begin(
      paneContentID: paneContentID,
      generation: generation,
      binding: SSHCapabilityGenerationEligibility.Binding(
        launchIdentity: launchIdentity,
        capturedEnvironment: capturedEnvironment
      )
    )
    let agentPolicy = SSHCapabilityAgentAuthenticationPolicy.resolve(for: launchIdentity)
    do {
      let environment = SSHCapabilityEnvironmentPolicy.profile(
        captured: capturedEnvironment,
        agentAuthentication: agentPolicy
      )
      let launch = try ResolvedSSHCapabilityLaunch.resolve(
        paneContentID: paneContentID,
        connectionGeneration: generation,
        launchIdentity: launchIdentity
      )
      let resolved = SSHCapabilityResolvedContract(
        launch: launch,
        environment: environment,
        argvBuilder: argvBuilder,
        eligibility: eligibility
      )
      try eligibility.finishResolution()
      return resolved
    } catch {
      let refusal = error as? SSHCapabilityLaunchResolverError ?? .configEvaluationUnavailable
      eligibility.failResolution(refusal)
      throw refusal
    }
  }
}
