import Foundation

public enum SSHProcessState: String, Sendable, Codable, Equatable, CaseIterable {
  case notStarted = "not_started"
  case launching
  case running
  case exited
  case cancelled
  case launchFailed = "launch_failed"
}

public struct SSHProcessGeneration: Sendable, Equatable, Hashable {
  private let value: String

  public init() {
    self.value = UUID().uuidString
  }

  public init(managed resource: ServerSSHConnectionResource) {
    self.value = "\(resource.connectionID)/\(resource.generation)"
  }
}

public enum SSHProcessLaunchFailureCode: String, Sendable, Codable, Equatable, CaseIterable {
  case invalidInvocation = "invalid_invocation"
  case runtimeUnavailable = "runtime_unavailable"
  case surfacePreparationFailed = "surface_preparation_failed"
  case factorySetupFailed = "factory_setup_failed"
  case executableUnavailable = "executable_unavailable"
  case spawnFailed = "spawn_failed"
  case execFailed = "exec_failed"
}

public enum SSHProcessExitDisposition: Sendable, Equatable {
  case exitStatus(Int32)
  case signal(Int32)
  case unknown
}

public enum SSHProcessLifecycleLimits {
  public static let maximumRuntimeDurationNanos: UInt64 = 365 * 24 * 60 * 60 * 1_000_000_000
}

public struct SSHProcessLifecycleSnapshot: Sendable, Equatable {
  public let generation: SSHProcessGeneration
  public let state: SSHProcessState
  public let launchFailureCode: SSHProcessLaunchFailureCode?
  public let exitDisposition: SSHProcessExitDisposition?
  public let runtimeDurationNanos: UInt64?

  public init(generation: SSHProcessGeneration) {
    self.init(generation: generation, state: .notStarted)
  }

  public init(managed snapshot: ServerSSHConnectionSnapshot) {
    self.init(
      generation: SSHProcessGeneration(managed: snapshot.resource),
      state: snapshot.processState,
      exitDisposition: snapshot.exitCode.map { .exitStatus(Int32(clamping: $0)) })
  }

  fileprivate init(
    generation: SSHProcessGeneration,
    state: SSHProcessState,
    launchFailureCode: SSHProcessLaunchFailureCode? = nil,
    exitDisposition: SSHProcessExitDisposition? = nil,
    runtimeDurationNanos: UInt64? = nil
  ) {
    self.generation = generation
    self.state = state
    self.launchFailureCode = launchFailureCode
    self.exitDisposition = exitDisposition
    self.runtimeDurationNanos = runtimeDurationNanos
  }
}

public enum SSHProcessLifecycleEvent: Sendable, Equatable {
  case launchRequested(generation: SSHProcessGeneration)
  case execSucceeded(generation: SSHProcessGeneration)
  case launchFailed(generation: SSHProcessGeneration, code: SSHProcessLaunchFailureCode)
  case processExited(
    generation: SSHProcessGeneration,
    disposition: SSHProcessExitDisposition,
    runtimeDurationNanos: UInt64? = nil
  )
  case cancelled(generation: SSHProcessGeneration)

  fileprivate var generation: SSHProcessGeneration {
    switch self {
    case .launchRequested(let generation),
      .execSucceeded(let generation),
      .launchFailed(let generation, _),
      .processExited(let generation, _, _),
      .cancelled(let generation):
      generation
    }
  }
}

public enum SSHProcessLifecycleReducer {
  public static func reduce(
    _ snapshot: SSHProcessLifecycleSnapshot,
    event: SSHProcessLifecycleEvent
  ) -> SSHProcessLifecycleSnapshot? {
    guard event.generation == snapshot.generation else {
      return nil
    }

    switch (snapshot.state, event) {
    case (.notStarted, .launchRequested):
      return SSHProcessLifecycleSnapshot(generation: snapshot.generation, state: .launching)
    case (.launching, .execSucceeded):
      return SSHProcessLifecycleSnapshot(generation: snapshot.generation, state: .running)
    case (.launching, .launchFailed(_, let code)):
      return SSHProcessLifecycleSnapshot(
        generation: snapshot.generation,
        state: .launchFailed,
        launchFailureCode: code
      )
    case (.launching, .cancelled), (.running, .cancelled):
      return SSHProcessLifecycleSnapshot(generation: snapshot.generation, state: .cancelled)
    case (.running, .processExited(_, let disposition, let runtimeDurationNanos)):
      return SSHProcessLifecycleSnapshot(
        generation: snapshot.generation,
        state: .exited,
        exitDisposition: disposition,
        runtimeDurationNanos: runtimeDurationNanos.map {
          min($0, SSHProcessLifecycleLimits.maximumRuntimeDurationNanos)
        }
      )
    default:
      return nil
    }
  }
}
