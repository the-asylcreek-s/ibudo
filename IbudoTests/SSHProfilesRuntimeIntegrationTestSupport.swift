import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage

@testable import IbudoAppShell

#if !IBUDO_COMPONENT_TESTS
  @testable import IbudoDebug
#endif

extension SSHProfileActionHandlers {
  static func storeFixture(
    storage: SSHProfileStore,
    runtime: SSHProfileRuntimeStore,
    present:
      @escaping @Sendable (SSHProfileActionPresentationRequest) -> SSHProfileActionEffectResult
  ) -> SSHProfileActionHandlers {
    SSHProfileActionHandlers(
      readProfile: storage.profile(id:),
      readRecoveryIntent: storage.recoveryIntent(id:),
      readInvalidDeletionToken: { id in
        switch try storage.invalidDeletionToken(id: id) {
        case .succeeded(let token):
          return .succeeded(SSHInvalidProfileDeletionIntent(profileID: id, token: token))
        case .missing: return .missing
        case .stale: return .stale
        case .unavailable: return .unavailable
        case .failed(let code): return .failed(code)
        }
      },
      createProfile: storage.createProfile(draft:),
      updateProfile: storage.updateProfile(id:expectedRevision:draft:),
      recoverProfile: storage.recoverProfile(id:token:draft:),
      duplicateProfile: storage.duplicateProfile(sourceID:expectedRevision:),
      deleteProfile: storage.deleteProfile(id:expectedRevision:),
      deleteInvalidProfile: storage.deleteInvalidProfile(id:token:),
      setFavorite: storage.setFavorite(id:expectedRevision:isFavorite:),
      refresh: {
        MainActor.assumeIsolated { runtime.refresh() }
        return .succeeded
      },
      present: present)
  }
}

final class SSHProfilesCountingStoreLoader: @unchecked Sendable {
  private let lock = NSLock()
  private let operation: @Sendable () throws -> [SSHProfileReadResult]
  private var calls = 0

  init(_ operation: @escaping @Sendable () throws -> [SSHProfileReadResult]) {
    self.operation = operation
  }

  var callCount: Int { lock.withLock { calls } }

  func load() throws -> [SSHProfileReadResult] {
    lock.withLock { calls += 1 }
    return try operation()
  }
}

final class SSHProfilesPresentationRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var storedRequests: [SSHProfileActionPresentationRequest] = []
  var requests: [SSHProfileActionPresentationRequest] { lock.withLock { storedRequests } }

  func record(_ request: SSHProfileActionPresentationRequest) -> SSHProfileActionEffectResult {
    lock.withLock { storedRequests.append(request) }
    return .succeeded
  }
}

final class SSHProfilesMutableProfileReader: @unchecked Sendable {
  private let lock = NSLock()
  private var storedResult: SSHProfileReadResult?

  init(_ result: SSHProfileReadResult?) {
    storedResult = result
  }

  var result: SSHProfileReadResult? {
    get { lock.withLock { storedResult } }
    set { lock.withLock { storedResult = newValue } }
  }

  func read(_ id: UUID) -> SSHProfileReadResult? {
    lock.withLock {
      guard storedResult?.profileID == id else { return nil }
      return storedResult
    }
  }
}

struct SSHProfilesLaunchAttempt: Equatable {
  let profileID: UUID
  let at: Date
}

final class SSHProfilesRecencyRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private let outcome: SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement>
  private var storedAttempts: [SSHProfilesLaunchAttempt] = []

  init(_ outcome: SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement>) {
    self.outcome = outcome
  }

  var attempts: [SSHProfilesLaunchAttempt] { lock.withLock { storedAttempts } }

  func record(
    _ profileID: UUID,
    _ at: Date
  ) -> SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> {
    lock.withLock { storedAttempts.append(SSHProfilesLaunchAttempt(profileID: profileID, at: at)) }
    return outcome
  }
}

final class SSHProfilesOperationScheduler: @unchecked Sendable {
  private let lock = NSLock()
  private var operations: [@Sendable () -> Void] = []

  func schedule(_ operation: @escaping @Sendable () -> Void) {
    lock.withLock { operations.append(operation) }
  }

  func runAll() {
    let pending = lock.withLock {
      let pending = operations
      operations.removeAll()
      return pending
    }
    for operation in pending { operation() }
  }

  var pendingCount: Int {
    lock.withLock { operations.count }
  }
}

final class SSHProfilesLaunchDiagnosticRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var storedRecords: [SSHProfileLaunchAttemptDiagnostic] = []
  var records: [SSHProfileLaunchAttemptDiagnostic] { lock.withLock { storedRecords } }

  func record(_ diagnostic: SSHProfileLaunchAttemptDiagnostic) {
    lock.withLock { storedRecords.append(diagnostic) }
  }
}

extension SSHProfileReadResult {
  var profileID: UUID? {
    switch self {
    case .valid(let profile): profile.id
    case .invalid(let invalid): invalid.profileID
    }
  }
}

enum SSHProfilesLoaderFailure: Error {
  case failed
}

enum SSHProfilesTestFailure: Error {
  case missingPrompt
}

final class SSHProfilesProfileLoader: @unchecked Sendable {
  private let lock = NSLock()
  private var results: [Result<[SSHProfileReadResult], Error>]
  private var calls = 0

  init(_ results: [Result<[SSHProfileReadResult], Error>]) {
    self.results = results
  }

  var callCount: Int { lock.withLock { calls } }

  func load() throws -> [SSHProfileReadResult] {
    try lock.withLock {
      calls += 1
      return try results.removeFirst().get()
    }
  }
}

final class SSHProfilesOverlappingLoader: @unchecked Sendable {
  private let lock = NSLock()
  private let finishFirst = DispatchSemaphore(value: 0)
  private let first: [SSHProfileReadResult]
  private let second: [SSHProfileReadResult]
  private var calls = 0
  private var firstLoadStarted = false
  private var firstLoadWaiters: [CheckedContinuation<Void, Never>] = []

  init(first: [SSHProfileReadResult], second: [SSHProfileReadResult]) {
    self.first = first
    self.second = second
  }

  var callCount: Int { lock.withLock { calls } }

  func load() -> [SSHProfileReadResult] {
    let call = lock.withLock {
      calls += 1
      return calls
    }
    guard call == 1 else { return second }
    let waiters = lock.withLock {
      firstLoadStarted = true
      defer { firstLoadWaiters.removeAll() }
      return firstLoadWaiters
    }
    for waiter in waiters { waiter.resume() }
    finishFirst.wait()
    return first
  }

  func waitForFirstLoadToStart() async {
    await withCheckedContinuation { continuation in
      let resumeImmediately = lock.withLock {
        guard !firstLoadStarted else { return true }
        firstLoadWaiters.append(continuation)
        return false
      }
      if resumeImmediately {
        continuation.resume()
      }
    }
  }

  func finishFirstLoad() {
    finishFirst.signal()
  }
}
