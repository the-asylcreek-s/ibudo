import AppKit
import Foundation
import GhosttyTerminal
import IbudoCommands
import IbudoCore
import Security
import XCTest

@testable import IbudoDebug
@testable import IbudoServices
@testable import IbudoTerminalRuntime

@MainActor
final class SSHSecretInsertionSignedHostAcceptanceTests: XCTestCase {
  func testProtectedRetrievalReachesProductionComposedProfilePTYAndRealRaceFailsClosed()
    async throws
  {
    let environment = ProcessInfo.processInfo.environment
    try XCTSkipUnless(
      environment["IBUDO_SSH_SECRET_INSERTION_SIGNED_ACCEPTANCE"] == "1",
      "Set IBUDO_SSH_SECRET_INSERTION_SIGNED_ACCEPTANCE=1 to run isolated signed SSH secret insertion evidence."
    )
    let developmentTeam = try XCTUnwrap(environment["IBUDO_SSH_SECRET_INSERTION_DEVELOPMENT_TEAM"])
    let acceptanceRoot = URL(
      fileURLWithPath: try XCTUnwrap(
        environment["IBUDO_SSH_CREDENTIAL_ACCEPTANCE_STORAGE_ROOT"]),
      isDirectory: true)
    XCTAssertEqual(
      try AppDiagnosticsBootstrap.databasePathResolver(environment: environment).databaseURL(),
      acceptanceRoot.appendingPathComponent("server.sqlite"))

    let signing = try SSHSecretInsertionSignedAcceptanceSigning.capture()
    XCTAssertEqual(signing.identifier, "com.ibudo.app.debug")
    XCTAssertEqual(signing.teamIdentifier, developmentTeam)
    XCTAssertEqual(signing.keychainAccessGroups, ["\(developmentTeam).com.ibudo.app.debug"])

    let security = SSHSecretInsertionNamespaceGuardedSecurityClient(
      service: "com.ibudo.ssh-secret-insertion.acceptance.v2")
    let keychainStore = SSHCredentialKeychainStore(
      service: security.service,
      security: security.client)
    let credentialID = SSHCredentialID(
      UUID(uuidString: "84a2a762-dd5a-4b39-a8ec-d5ca413317ae")!)
    try Self.removeKnownResidue(store: keychainStore, credentialID: credentialID)
    addTeardownBlock {
      try Self.removeKnownResidue(store: keychainStore, credentialID: credentialID)
      try Self.verifyAbsent(store: keychainStore, credentialID: credentialID)
    }

    let secret = Data("signed-ssh-secret-insertion-fixture".utf8)
    try keychainStore.add(id: credentialID, secret: secret)
    XCTAssertTrue(security.observedFixedPolicyAdd)

    let runtimeRoot = acceptanceRoot.appendingPathComponent("production-runtime", isDirectory: true)
    try FileManager.default.createDirectory(at: runtimeRoot, withIntermediateDirectories: true)
    let retrieval = SSHSecretInsertionSignedRetrievalPlan(
      credentialID: credentialID,
      live: {
        do { return .success(try keychainStore.retrieve(id: $0)) } catch let error
          as SSHCredentialKeychainError
        { return .failure(error) } catch { return .failure(.failed) }
      },
      raceValue: secret)
    let sessionFactory = SSHSecretInsertionControlledSessionFactory(secretByteCount: secret.count)
    let adapter = GhosttyTerminalRuntimeAdapter(
      localServerSocketPath: "/nonexistent/ibudo-test.sock", sshSessionFactory: sessionFactory)
    let fixture = try await SSHSecretInsertionEvidenceRuntimeFixture(
      root: runtimeRoot,
      adapter: adapter,
      credentialID: credentialID,
      retrieve: retrieval.retrieve)
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 900, height: 500),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    addTeardownBlock { @MainActor in
      sessionFactory.close()
      await fixture.close(retaining: window)
    }

    let paneID = try await fixture.connectProfile()
    try await fixture.attachAndFocus(paneID: paneID, window: window)
    try await Self.waitUntil { sessionFactory.output.data == Data("|ready|".utf8) }
    sessionFactory.output.removeAll()
    let generation = try XCTUnwrap(
      fixture.runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: paneID)?.generation)

    let first: ActionDispatchResult = try await fixture.runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: SSHSecretInsertionActionID.loginPassword),
      context: fixture.runtime.currentActionContext(focusedWindowID: "main-window"))
    XCTAssertEqual(
      first,
      .succeeded(ActionDispatchReceipt(actionID: SSHSecretInsertionActionID.loginPassword)))
    try await Self.waitUntil {
      sessionFactory.output.data.contains(Data("|first|".utf8))
    }
    XCTAssertEqual(sessionFactory.output.data, secret + Data("|first|".utf8))
    XCTAssertFalse(sessionFactory.output.data.contains(0x0A))
    XCTAssertFalse(sessionFactory.output.data.contains(0x0D))
    XCTAssertEqual(security.copyMatchingCount, 1)

    let cancelled = Task {
      try await fixture.runtime.actionDispatcher.dispatchAsync(
        ActionRequest(id: SSHSecretInsertionActionID.loginPassword),
        context: fixture.runtime.currentActionContext(focusedWindowID: "main-window"))
    }
    cancelled.cancel()
    _ = try? await cancelled.value
    XCTAssertEqual(security.copyMatchingCount, 1)

    let beforeRaceOutput = sessionFactory.output.data
    let race = Task {
      try await fixture.runtime.actionDispatcher.dispatchAsync(
        ActionRequest(id: SSHSecretInsertionActionID.loginPassword),
        context: fixture.runtime.currentActionContext(focusedWindowID: "main-window"))
    }
    await retrieval.waitUntilRaceRetrievalStarted()
    XCTAssertTrue(
      fixture.runtime.terminalRuntimeRegistry.recordSSHProcessExit(
        paneID,
        report: TerminalProcessExitReport(
          status: .exited(code: 0),
          runtimeDurationNanos: 1,
          source: .runtimeStatusOnly)))
    retrieval.releaseRaceRetrieval()
    let raceResult: ActionDispatchResult = try await race.value
    XCTAssertEqual(
      raceResult,
      .unavailable(
        ActionUnavailable(
          reason:
            "SSH secret insertion is unavailable in the current context. Nothing was delivered.",
          diagnosticCode: "ssh_secret_insertion_unavailable")))
    XCTAssertEqual(sessionFactory.output.data, beforeRaceOutput)
    XCTAssertEqual(retrieval.requestedIDs, [credentialID, credentialID])
    XCTAssertEqual(sessionFactory.originalRequests.count, 1)
    guard case .profile(let profileID, _, _) = sessionFactory.originalRequests[0].launchIdentity
    else { return XCTFail("Expected production profile-backed launch identity") }
    XCTAssertEqual(profileID, fixture.profile.id)
    XCTAssertEqual(sessionFactory.originalRequests[0].paneContentID, paneID)
    XCTAssertEqual(sessionFactory.originalRequests[0].generation, generation)
    XCTAssertFalse(security.queriedProductionNamespace)
  }

  private static func removeKnownResidue(
    store: SSHCredentialKeychainStore,
    credentialID: SSHCredentialID
  ) throws {
    do { try store.delete(id: credentialID) } catch SSHCredentialKeychainError.itemMissing {}
  }

  private static func verifyAbsent(
    store: SSHCredentialKeychainStore,
    credentialID: SSHCredentialID
  ) throws {
    do {
      _ = try store.retrieve(id: credentialID)
      XCTFail("Signed acceptance credential remained after cleanup")
    } catch SSHCredentialKeychainError.itemMissing {
    }
  }

  private static func waitUntil(
    _ condition: @escaping @Sendable () -> Bool
  ) async throws {
    for _ in 0..<300 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHSecretInsertionSignedAcceptanceFailure.timedOut
  }
}

private enum SSHSecretInsertionSignedAcceptanceFailure: Error {
  case timedOut
}

private struct SSHSecretInsertionSignedAcceptanceSigning {
  let identifier: String
  let teamIdentifier: String
  let keychainAccessGroups: [String]

  static func capture() throws -> Self {
    var code: SecCode?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code else {
      throw SSHCredentialKeychainError.failed
    }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else {
      throw SSHCredentialKeychainError.failed
    }
    var information: CFDictionary?
    guard
      SecCodeCopySigningInformation(
        staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
      let signing = information as? [CFString: Any],
      let identifier = signing[kSecCodeInfoIdentifier] as? String,
      let teamIdentifier = signing[kSecCodeInfoTeamIdentifier] as? String,
      let entitlements = signing[kSecCodeInfoEntitlementsDict] as? [String: Any],
      let groups = entitlements["keychain-access-groups"] as? [String]
    else {
      throw SSHCredentialKeychainError.failed
    }
    return Self(
      identifier: identifier,
      teamIdentifier: teamIdentifier,
      keychainAccessGroups: groups)
  }
}

private final class SSHSecretInsertionNamespaceGuardedSecurityClient: @unchecked Sendable {
  let service: String
  private let live = SSHCredentialSecurityClient.live
  private let lock = NSLock()
  private var productionQuery = false
  private var fixedPolicyAdd = false
  private var copyCount = 0

  init(service: String) {
    self.service = service
  }

  var queriedProductionNamespace: Bool { lock.withLock { productionQuery } }
  var observedFixedPolicyAdd: Bool { lock.withLock { fixedPolicyAdd } }
  var copyMatchingCount: Int { lock.withLock { copyCount } }

  lazy var client = SSHCredentialSecurityClient(
    add: { [unowned self] query in
      guard accepts(query) else { return errSecParam }
      lock.withLock {
        fixedPolicyAdd =
          query[kSecAttrAccessControl] != nil
          && query[kSecUseDataProtectionKeychain] as? Bool == true
          && query[kSecAttrSynchronizable] as? Bool == false
      }
      return live.add(query)
    },
    copyMatching: { [unowned self] query in
      guard accepts(query) else { return (errSecParam, nil) }
      lock.withLock { copyCount += 1 }
      return live.copyMatching(query)
    },
    update: { [unowned self] query, attributes in
      guard accepts(query) else { return errSecParam }
      return live.update(query, attributes)
    },
    delete: { [unowned self] query in
      guard accepts(query) else { return errSecParam }
      return live.delete(query)
    })

  private func accepts(_ query: [CFString: Any]) -> Bool {
    let queryService = query[kSecAttrService] as? String
    if queryService == SSHCredentialKeychainStore.productionService {
      lock.withLock { productionQuery = true }
    }
    return queryService == service
  }
}

private final class SSHSecretInsertionSignedRetrievalPlan: @unchecked Sendable {
  typealias Retrieval = @Sendable (SSHCredentialID) -> Result<Data, SSHCredentialKeychainError>

  private let credentialID: SSHCredentialID
  private let live: Retrieval
  private let raceValue: Data
  private let lock = NSLock()
  private let raceRelease = DispatchSemaphore(value: 0)
  private var requests: [SSHCredentialID] = []
  private var raceDidStart = false

  init(credentialID: SSHCredentialID, live: @escaping Retrieval, raceValue: Data) {
    self.credentialID = credentialID
    self.live = live
    self.raceValue = raceValue
  }

  var requestedIDs: [SSHCredentialID] { lock.withLock { requests } }

  func retrieve(_ id: SSHCredentialID) -> Result<Data, SSHCredentialKeychainError> {
    let count = lock.withLock {
      requests.append(id)
      return requests.count
    }
    guard id == credentialID else { return .failure(.itemMissing) }
    guard count > 1 else { return live(id) }
    lock.withLock { raceDidStart = true }
    raceRelease.wait()
    return .success(raceValue)
  }

  func waitUntilRaceRetrievalStarted() async {
    while !lock.withLock({ raceDidStart }) {
      await Task.yield()
    }
  }

  func releaseRaceRetrieval() {
    raceRelease.signal()
  }
}

@MainActor
private final class SSHSecretInsertionControlledSessionFactory: SSHTerminalSessionFactory {
  let output = SSHSecretInsertionSignedDataBuffer()
  private let secretByteCount: Int
  private let foundation = FoundationSSHTerminalSessionFactory()
  private(set) var originalRequests: [SSHTerminalLaunchRequest] = []
  private var session: HostManagedSSHTerminalSession?

  init(secretByteCount: Int) {
    self.secretByteCount = secretByteCount
  }

  func startSession(
    for request: SSHTerminalLaunchRequest,
    terminalSession: InMemoryTerminalSession,
    outputBridge: SSHTerminalOutputReceiving,
    onExec: @escaping @MainActor () -> Void,
    onExit: @escaping @MainActor (TerminalProcessExitReport) -> Void
  ) throws -> HostManagedSSHTerminalSession {
    originalRequests.append(request)
    let controlled = SSHTerminalLaunchRequest(
      workspaceTabID: request.workspaceTabID,
      paneContentID: request.paneContentID,
      paneIndex: request.paneIndex,
      launchIdentity: request.launchIdentity,
      argv: SSHInvocation(
        executable: "/bin/sh",
        arguments: [
          "-c",
          "stty -echo -icanon min 1 time 0; printf '|ready|'; dd bs=1 count=\(secretByteCount) 2>/dev/null; printf '|first|'; dd bs=1 count=\(secretByteCount) 2>/dev/null; printf '|second|'",
        ]),
      generation: request.generation)
    let capture = BoundedSSHTerminalOutputBridge(deliver: { [output] data in
      output.append(data)
      return true
    })
    let session = try foundation.startSession(
      for: controlled,
      terminalSession: terminalSession,
      outputBridge: capture,
      onExec: onExec,
      onExit: onExit)
    self.session = session
    return session
  }

  func close() {
    session?.close()
  }
}

private final class SSHSecretInsertionSignedDataBuffer: @unchecked Sendable {
  private let lock = NSLock()
  private var storage = Data()

  var data: Data { lock.withLock { storage } }

  func append(_ data: Data) {
    lock.withLock { storage.append(data) }
  }

  func removeAll() {
    lock.withLock { storage.removeAll() }
  }
}
