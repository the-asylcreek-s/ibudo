import Foundation
import GRDB
import IbudoCore
import IbudoStorage
import Security
import XCTest

@testable import IbudoDebug
@testable import IbudoServices

@MainActor
final class SSHCredentialKeychainProtectedAddTests: XCTestCase {
  func testProtectedAddAndExactCleanupInSignedPrivateGroup() async throws {
    let environment = ProcessInfo.processInfo.environment
    try XCTSkipUnless(
      environment["IBUDO_SSH_CREDENTIAL_PROTECTED_ADD"] == "1",
      "Set IBUDO_SSH_CREDENTIAL_PROTECTED_ADD=1 to run isolated Keychain evidence.")
    let developmentTeam = try XCTUnwrap(
      environment["IBUDO_SSH_CREDENTIAL_DEVELOPMENT_TEAM"])
    let storageRoot = URL(
      fileURLWithPath: try XCTUnwrap(
        environment["IBUDO_SSH_CREDENTIAL_ACCEPTANCE_STORAGE_ROOT"]),
      isDirectory: true)
    let databaseURL = storageRoot.appendingPathComponent("server.sqlite")
    XCTAssertEqual(
      try AppDiagnosticsBootstrap.databasePathResolver(environment: environment).databaseURL(),
      databaseURL)
    XCTAssertTrue(FileManager.default.fileExists(atPath: databaseURL.path))
    XCTAssertEqual(try Self.pendingDeletionCount(databaseURL: databaseURL), 0)
    let installation = try XCTUnwrap(IbudoApp.sshCredentialProductionComposition)
    _ = await installation.startupRepairTask.value
    XCTAssertEqual(try Self.pendingDeletionCount(databaseURL: databaseURL), 0)

    let service = "com.ibudo.ssh-credential.acceptance.v2"
    XCTAssertNotEqual(service, SSHCredentialKeychainStore.productionService)
    let guardedSecurity = NamespaceGuardedSecurityClient(service: service)
    let id = SSHCredentialID(
      UUID(uuidString: "a580292b-c739-4a13-9fd8-5422f49b1651")!)
    let store = SSHCredentialKeychainStore(
      service: service,
      security: guardedSecurity.client,
      mutationAuthenticationUI: .fail)

    let evidence = try await Self.runOffMain(store: store, id: id)

    XCTAssertTrue(evidence.ranOffMain)
    XCTAssertEqual(evidence.signing.identifier, "com.ibudo.app.debug")
    XCTAssertEqual(evidence.signing.teamIdentifier, developmentTeam)
    XCTAssertTrue(evidence.signing.hasCertificates)
    XCTAssertEqual(
      evidence.signing.keychainAccessGroups,
      ["\(developmentTeam).com.ibudo.app.debug"])
    XCTAssertEqual(evidence.lifecycle.duplicateAdd, .duplicateItem)
    XCTAssertTrue(
      [
        ProtectedReplacementOutcome.replaced,
        .authenticationRequired,
      ].contains(evidence.lifecycle.replacement))
    XCTAssertEqual(evidence.lifecycle.cleanup, .deleted)
    XCTAssertEqual(evidence.lifecycle.secondDelete, .itemMissing)
    XCTAssertFalse(guardedSecurity.queriedProductionNamespace)
  }

  nonisolated private static func runOffMain(
    store: SSHCredentialKeychainStore,
    id: SSHCredentialID
  ) async throws -> SignedAcceptanceEvidence {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(
          with: Result {
            SignedAcceptanceEvidence(
              signing: try signedPrivateAccessGroupEvidence(),
              lifecycle: try runProtectedLifecycle(store: store, id: id),
              ranOffMain: !Thread.isMainThread)
          })
      }
    }
  }

  nonisolated private static func runProtectedLifecycle(
    store: SSHCredentialKeychainStore,
    id: SSHCredentialID
  ) throws -> ProtectedLifecycleOutcome {
    try removeKnownResidue(store: store, id: id)
    let bodyResult: Result<ProtectedLifecycleBodyOutcome, Error>
    do {
      try store.add(id: id, secret: Data(repeating: 0x41, count: 32))
      bodyResult = Result { try runProtectedBody(store: store, id: id) }
    } catch {
      bodyResult = .failure(error)
    }
    let cleanupResult = Result { try exactCleanup(store: store, id: id) }
    if case .failure(let cleanupError) = cleanupResult { throw cleanupError }
    let body = try bodyResult.get()
    return ProtectedLifecycleOutcome(
      duplicateAdd: body.duplicateAdd,
      replacement: body.replacement,
      cleanup: .deleted,
      secondDelete: .itemMissing)
  }

  nonisolated private static func runProtectedBody(
    store: SSHCredentialKeychainStore,
    id: SSHCredentialID
  ) throws -> ProtectedLifecycleBodyOutcome {
    let duplicateAdd: ProtectedDuplicateAddOutcome
    do {
      try store.add(id: id, secret: Data(repeating: 0x42, count: 32))
      throw ProtectedLifecycleFailure.duplicateAddSucceeded
    } catch SSHCredentialKeychainError.duplicateItem {
      duplicateAdd = .duplicateItem
    }

    let replacement: ProtectedReplacementOutcome
    do {
      try store.replace(id: id, secret: Data(repeating: 0x43, count: 32))
      replacement = .replaced
    } catch SSHCredentialKeychainError.lockedOrUnavailable,
      SSHCredentialKeychainError.authenticationDenied,
      SSHCredentialKeychainError.cancelled
    {
      replacement = .authenticationRequired
    }

    return ProtectedLifecycleBodyOutcome(
      duplicateAdd: duplicateAdd,
      replacement: replacement)
  }

  nonisolated private static func removeKnownResidue(
    store: SSHCredentialKeychainStore,
    id: SSHCredentialID
  ) throws {
    do {
      try store.delete(id: id)
    } catch SSHCredentialKeychainError.itemMissing {
      return
    }
    try assertMissing(store: store, id: id)
  }

  nonisolated private static func exactCleanup(
    store: SSHCredentialKeychainStore,
    id: SSHCredentialID
  ) throws {
    do {
      try store.delete(id: id)
    } catch SSHCredentialKeychainError.itemMissing {
    }
    try assertMissing(store: store, id: id)
  }

  nonisolated private static func assertMissing(
    store: SSHCredentialKeychainStore,
    id: SSHCredentialID
  ) throws {
    do {
      try store.delete(id: id)
      throw ProtectedLifecycleFailure.secondDeleteSucceeded
    } catch SSHCredentialKeychainError.itemMissing {
    }
  }

  nonisolated private static func pendingDeletionCount(databaseURL: URL) throws -> Int {
    try DatabaseQueue(path: databaseURL.path).read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ssh_credential_pending_deletions") ?? -1
    }
  }

  nonisolated private static func signedPrivateAccessGroupEvidence() throws
    -> SignedPrivateAccessGroupEvidence
  {
    var code: SecCode?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let currentCode = code else {
      throw SSHCredentialKeychainError.failed
    }
    guard SecCodeCheckValidity(currentCode, [], nil) == errSecSuccess else {
      throw SSHCredentialKeychainError.failed
    }

    var staticCode: SecStaticCode?
    guard
      SecCodeCopyStaticCode(currentCode, [], &staticCode) == errSecSuccess,
      let currentStaticCode = staticCode
    else {
      throw SSHCredentialKeychainError.failed
    }
    var information: CFDictionary?
    guard
      SecCodeCopySigningInformation(
        currentStaticCode,
        SecCSFlags(rawValue: kSecCSSigningInformation),
        &information) == errSecSuccess,
      let signing = information as? [CFString: Any],
      let identifier = signing[kSecCodeInfoIdentifier] as? String,
      let teamIdentifier = signing[kSecCodeInfoTeamIdentifier] as? String,
      let entitlements = signing[kSecCodeInfoEntitlementsDict] as? [String: Any],
      let keychainAccessGroups = entitlements["keychain-access-groups"] as? [String]
    else {
      throw SSHCredentialKeychainError.failed
    }
    return SignedPrivateAccessGroupEvidence(
      identifier: identifier,
      teamIdentifier: teamIdentifier,
      hasCertificates: signing[kSecCodeInfoCertificates] != nil,
      keychainAccessGroups: keychainAccessGroups)
  }
}

private struct SignedPrivateAccessGroupEvidence: Sendable {
  let identifier: String
  let teamIdentifier: String
  let hasCertificates: Bool
  let keychainAccessGroups: [String]
}

private struct SignedAcceptanceEvidence: Sendable {
  let signing: SignedPrivateAccessGroupEvidence
  let lifecycle: ProtectedLifecycleOutcome
  let ranOffMain: Bool
}

private struct ProtectedLifecycleOutcome: Sendable {
  let duplicateAdd: ProtectedDuplicateAddOutcome
  let replacement: ProtectedReplacementOutcome
  let cleanup: ProtectedCleanupOutcome
  let secondDelete: ProtectedMissingOutcome
}

private struct ProtectedLifecycleBodyOutcome: Sendable {
  let duplicateAdd: ProtectedDuplicateAddOutcome
  let replacement: ProtectedReplacementOutcome
}

private enum ProtectedDuplicateAddOutcome: Sendable, Equatable {
  case duplicateItem
}

private enum ProtectedReplacementOutcome: Sendable, Equatable {
  case replaced
  case authenticationRequired
}

private enum ProtectedCleanupOutcome: Sendable, Equatable {
  case deleted
}

private enum ProtectedMissingOutcome: Sendable, Equatable {
  case itemMissing
}

private enum ProtectedLifecycleFailure: Error {
  case duplicateAddSucceeded
  case secondDeleteSucceeded
}

private final class NamespaceGuardedSecurityClient: @unchecked Sendable {
  private let service: String
  private let live = SSHCredentialSecurityClient.live
  private(set) var queriedProductionNamespace = false

  init(service: String) {
    self.service = service
  }

  lazy var client = SSHCredentialSecurityClient(
    add: { [unowned self] query in
      guard accepts(query) else { return errSecParam }
      return live.add(query)
    },
    copyMatching: { [unowned self] query in
      guard accepts(query) else { return (errSecParam, nil) }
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
      queriedProductionNamespace = true
    }
    return queryService == service
  }
}
