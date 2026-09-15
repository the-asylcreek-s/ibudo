import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

public enum SSHCapabilityLaunchResolverError: Error, Sendable, Equatable {
  case configEvaluationUnavailable
  case invalidEffectiveConfiguration
  case effectiveProxyUnsupported
  case unsupportedMatchExec
  case unsupportedDynamicInclude
  case unsupportedDynamicMatch
  case manualConfigDrift
  case generationAlreadyResolved
  case generationIdentityMismatch
  case generationEnded
}

public struct SSHCapabilityEffectiveConfiguration: Sendable, Equatable {
  public let hostName: String?
  public let user: String?
  public let port: Int?
  public let proxyJump: String?
  public let proxyCommand: String?
  public let canonicalizeHostname: String?
  public let digest: UInt64
}

public enum SSHCapabilitySpawnAuthorizationError: Error, Sendable, Equatable {
  case alreadyConsumed
}

final class SSHCapabilitySpawnAuthorization: @unchecked Sendable {
  private let snapshot: SSHManualConfigGraphSnapshot?
  private let environment: [String: String]
  private let eligibility: SSHCapabilityGenerationEligibility
  private let lock = NSLock()
  private var consumed = false

  init(
    snapshot: SSHManualConfigGraphSnapshot?,
    environment: [String: String],
    eligibility: SSHCapabilityGenerationEligibility = SSHCapabilityGenerationEligibility()
  ) {
    self.snapshot = snapshot
    self.environment = environment
    self.eligibility = eligibility
  }

  func consume() throws -> SSHManualConfigGraphLease? {
    lock.lock()
    guard !consumed else {
      lock.unlock()
      throw SSHCapabilitySpawnAuthorizationError.alreadyConsumed
    }
    consumed = true
    lock.unlock()
    return try eligibility.acquire(snapshot: snapshot, environment: environment)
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
  private var ownedSnapshot: SSHManualConfigGraphSnapshot?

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

  func attach(snapshot: SSHManualConfigGraphSnapshot) throws {
    condition.lock()
    guard case .resolving = state else {
      let error = stateError
      condition.unlock()
      try? snapshot.cleanup()
      throw error
    }
    ownedSnapshot = snapshot
    condition.unlock()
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
    let snapshot = ownedSnapshot
    ownedSnapshot = nil
    condition.broadcast()
    condition.unlock()
    try? snapshot?.cleanup()
  }

  func end() {
    condition.lock()
    state = .ended
    let snapshot = ownedSnapshot
    ownedSnapshot = nil
    condition.broadcast()
    condition.unlock()
    try? snapshot?.cleanup()
  }

  func ensureEligible() throws {
    condition.lock()
    defer { condition.unlock() }
    if case .failed(let refusal) = state { throw refusal }
    if case .ended = state { throw SSHCapabilityLaunchResolverError.generationEnded }
  }

  func acquire(
    snapshot: SSHManualConfigGraphSnapshot?, environment: [String: String]
  ) throws -> SSHManualConfigGraphLease? {
    condition.lock()
    if case .failed(let refusal) = state {
      condition.unlock()
      throw refusal
    }
    if case .ended = state {
      condition.unlock()
      throw SSHCapabilityLaunchResolverError.generationEnded
    }
    guard let snapshot else {
      condition.unlock()
      return nil
    }
    do {
      try snapshot.validateSourcesUnchanged(environment: environment)
    } catch {
      state = .failed(.manualConfigDrift)
      let ownedSnapshot = ownedSnapshot
      self.ownedSnapshot = nil
      condition.broadcast()
      condition.unlock()
      try? ownedSnapshot?.cleanup()
      throw SSHCapabilityLaunchResolverError.manualConfigDrift
    }
    do {
      let lease = try snapshot.acquireLease()
      condition.unlock()
      return lease
    } catch {
      if case .ended = state {
        condition.unlock()
        throw SSHCapabilityLaunchResolverError.generationEnded
      }
      if case .failed(let refusal) = state {
        condition.unlock()
        throw refusal
      }
      condition.unlock()
      throw error
    }
  }

  private var stateError: SSHCapabilityLaunchResolverError {
    switch state {
    case .resolving, .resolved:
      return .configEvaluationUnavailable
    case .failed(let refusal):
      return refusal
    case .ended:
      return .generationEnded
    }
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
  public let manualSnapshot: SSHManualConfigGraphSnapshot?
  public let effectiveConfiguration: SSHCapabilityEffectiveConfiguration?

  private let argvBuilder: SSHCapabilityArgvBuilder
  private let eligibility: SSHCapabilityGenerationEligibility

  fileprivate init(
    launch: ResolvedSSHCapabilityLaunch,
    environment: [String: String],
    manualSnapshot: SSHManualConfigGraphSnapshot?,
    effectiveConfiguration: SSHCapabilityEffectiveConfiguration?,
    argvBuilder: SSHCapabilityArgvBuilder,
    eligibility: SSHCapabilityGenerationEligibility
  ) {
    self.launch = launch
    self.environment = environment
    self.manualSnapshot = manualSnapshot
    self.effectiveConfiguration = effectiveConfiguration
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
        snapshot: manualSnapshot,
        environment: environment,
        eligibility: eligibility
      )
    )
  }

  public func cleanup() throws { try manualSnapshot?.cleanup() }
}

public struct SSHCapabilityLaunchResolver: Sendable {
  private let argvBuilder: SSHCapabilityArgvBuilder
  private let processAdapter: SSHCapabilityProcessAdapter
  private let generationOwner: SSHCapabilityGenerationOwner

  public init(
    argvBuilder: SSHCapabilityArgvBuilder = SSHCapabilityArgvBuilder(),
    processAdapter: SSHCapabilityProcessAdapter = SSHCapabilityProcessAdapter()
  ) {
    self.argvBuilder = argvBuilder
    self.processAdapter = processAdapter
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
    userConfigURL: URL?,
    systemConfigURL: URL?,
    capturedEnvironment: [String: String],
    temporaryDirectoryURL: URL = FileManager.default.temporaryDirectory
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
    switch launchIdentity {
    case .manual(let intent):
      let environment = SSHCapabilityEnvironmentPolicy.manual(
        captured: capturedEnvironment,
        agentAuthentication: agentPolicy
      )
      var capturedSnapshot: SSHManualConfigGraphSnapshot?
      do {
        let snapshot = try SSHManualConfigGraphSnapshot.capture(
          userConfigURL: userConfigURL,
          systemConfigURL: systemConfigURL,
          environment: environment,
          hostIntent: intent,
          temporaryDirectoryURL: temporaryDirectoryURL
        )
        capturedSnapshot = snapshot
        try eligibility.attach(snapshot: snapshot)
        let launch = try ResolvedSSHCapabilityLaunch.resolve(
          paneContentID: paneContentID,
          connectionGeneration: generation,
          launchIdentity: launchIdentity,
          manualConfigFilePath: snapshot.rootConfigURL.path
        )
        let invocation = try argvBuilder.buildEvaluationInvocation(for: launch)
        let evaluation = SSHCapabilityPreparedDestination(
          executablePath: invocation.executable,
          arguments: invocation.arguments,
          environment: environment,
          identity: SSHCapabilityProcessIdentity(
            paneContentID: paneContentID,
            generation: generation,
            role: .evaluation
          ),
          deadline: .seconds(5),
          stdoutLimit: 512 * 1024,
          stderrLimit: 64 * 1024,
          authorization: SSHCapabilitySpawnAuthorization(
            snapshot: snapshot,
            environment: environment,
            eligibility: eligibility
          )
        )
        let processResult = try await processAdapter.run(evaluation)
        guard processResult.exitCode == 0, !processResult.timedOut, !processResult.cancelled,
          !processResult.stdoutTruncated
        else { throw SSHCapabilityLaunchResolverError.configEvaluationUnavailable }
        let effective = try parseEffectiveConfiguration(processResult.stdout)
        guard effective.canonicalizeHostname == nil else {
          throw SSHCapabilityLaunchResolverError.unsupportedDynamicMatch
        }
        guard effective.proxyJump == nil, effective.proxyCommand == nil else {
          throw SSHCapabilityLaunchResolverError.effectiveProxyUnsupported
        }
        let resolved = SSHCapabilityResolvedContract(
          launch: launch,
          environment: environment,
          manualSnapshot: snapshot,
          effectiveConfiguration: effective,
          argvBuilder: argvBuilder,
          eligibility: eligibility
        )
        try eligibility.finishResolution()
        return resolved
      } catch {
        try? capturedSnapshot?.cleanup()
        let refusal = manualRefusal(for: error)
        eligibility.failResolution(refusal)
        throw refusal
      }
    case .profile:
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
          manualSnapshot: nil,
          effectiveConfiguration: nil,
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

  private func manualRefusal(for error: Error) -> SSHCapabilityLaunchResolverError {
    if let refusal = error as? SSHCapabilityLaunchResolverError { return refusal }
    guard let graphError = error as? SSHManualConfigGraphError else {
      return .configEvaluationUnavailable
    }
    switch graphError {
    case .unsupportedMatchExec:
      return .unsupportedMatchExec
    case .unsupportedDynamicInclude:
      return .unsupportedDynamicInclude
    case .unsupportedDynamicMatch:
      return .unsupportedDynamicMatch
    default:
      return .configEvaluationUnavailable
    }
  }

  private func parseEffectiveConfiguration(_ data: Data) throws
    -> SSHCapabilityEffectiveConfiguration
  {
    guard let output = String(data: data, encoding: .utf8) else {
      throw SSHCapabilityLaunchResolverError.invalidEffectiveConfiguration
    }
    let accepted = Set([
      "canonicalizehostname", "hostname", "user", "port", "proxyjump", "proxycommand",
    ])
    var values: [String: String] = [:]
    for rawLine in output.split(separator: "\n") {
      guard rawLine.utf8.count <= 16 * 1024 else {
        throw SSHCapabilityLaunchResolverError.invalidEffectiveConfiguration
      }
      let parts = rawLine.split(
        maxSplits: 1,
        omittingEmptySubsequences: true,
        whereSeparator: { $0 == " " || $0 == "\t" }
      )
      guard parts.count == 2 else {
        throw SSHCapabilityLaunchResolverError.invalidEffectiveConfiguration
      }
      let key = String(parts[0]).lowercased()
      if accepted.contains(key) { values[key] = String(parts[1]) }
    }
    let port = values["port"].flatMap(Int.init)
    if values["port"] != nil, port == nil {
      throw SSHCapabilityLaunchResolverError.invalidEffectiveConfiguration
    }
    let proxyJump = normalizedProxy(values["proxyjump"])
    let proxyCommand = normalizedProxy(values["proxycommand"])
    let canonicalizeHostname = normalizedCanonicalization(values["canonicalizehostname"])
    var digest: UInt64 = 14_695_981_039_346_656_037
    for key in accepted.sorted() {
      for byte in "\(key)=\(values[key] ?? "")\0".utf8 {
        digest = (digest ^ UInt64(byte)) &* 1_099_511_628_211
      }
    }
    return SSHCapabilityEffectiveConfiguration(
      hostName: values["hostname"],
      user: values["user"],
      port: port,
      proxyJump: proxyJump,
      proxyCommand: proxyCommand,
      canonicalizeHostname: canonicalizeHostname,
      digest: digest
    )
  }

  private func normalizedProxy(_ value: String?) -> String? {
    guard let value, !value.isEmpty, value.lowercased() != "none" else { return nil }
    return value
  }

  private func normalizedCanonicalization(_ value: String?) -> String? {
    guard let value else { return nil }
    return value.lowercased() == "no" || value.lowercased() == "false" ? nil : value
  }
}
