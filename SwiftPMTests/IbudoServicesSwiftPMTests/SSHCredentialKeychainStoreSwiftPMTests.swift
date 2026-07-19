import Foundation
import Security
import Testing

@testable import IbudoCore
@testable import IbudoServices

@Suite struct SSHCredentialKeychainStoreSwiftPMTests {
  private let id = SSHCredentialID(UUID(uuidString: "11111111-2222-3333-4444-555555555555")!)
  private let service = "com.ibudo.ssh-credential.v1"

  @Test func addUsesExactFixedProtectionDictionary() throws {
    let fake = RecordingSecurityClient()
    let accessControl = RecordingAccessControlFactory()
    let store = SSHCredentialKeychainStore(
      service: service,
      security: fake.client,
      accessControlFactory: accessControl.factory)

    try store.add(id: id, secret: Data("secret".utf8))

    let query = try #require(fake.addQueries.first)
    expectExactIdentity(query)
    #expect(Set(query.keys) == Set(baseKeys + [kSecValueData, kSecAttrAccessControl]))
    #expect(query[kSecValueData] as? Data == Data("secret".utf8))
    #expect(query[kSecAttrAccessControl] as? String == accessControl.sentinel)
    #expect(query[kSecAttrAccessible] == nil)
    #expect(accessControl.accessibilities.count == 1)
    #expect(
      accessControl.accessibilities.first as? String
        == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    #expect(accessControl.flags == [.userPresence])
    expectNoPresentationMetadata(query)
  }

  @Test func replacementChangesOnlySecretBytesForExactIdentity() throws {
    let fake = RecordingSecurityClient()
    let store = SSHCredentialKeychainStore(service: service, security: fake.client)

    try store.replace(id: id, secret: Data("replacement".utf8))

    let update = try #require(fake.updates.first)
    expectExactIdentity(update.query)
    #expect(Set(update.query.keys) == Set(baseKeys))
    #expect(Set(update.attributes.keys) == [kSecValueData])
    #expect(update.attributes[kSecValueData] as? Data == Data("replacement".utf8))
    #expect(update.attributes[kSecAttrAccessControl] == nil)
    #expect(update.attributes[kSecAttrAccessible] == nil)
    #expect(fake.copyQueries.isEmpty)
    #expect(fake.addQueries.isEmpty)
    #expect(fake.deleteQueries.isEmpty)
  }

  @Test func retrievalIsOnlyDataReturningQuery() throws {
    let fake = RecordingSecurityClient()
    fake.copyResult = Data("secret".utf8)
    let store = SSHCredentialKeychainStore(service: service, security: fake.client)

    #expect(try store.retrieve(id: id) == Data("secret".utf8))
    let query = try #require(fake.copyQueries.first)
    expectExactIdentity(query)
    #expect(Set(query.keys) == Set(baseKeys + [kSecReturnData, kSecMatchLimit]))
    #expect(query[kSecReturnData] as? Bool == true)
    #expect(query[kSecReturnAttributes] == nil)
    #expect(query[kSecUseAuthenticationContext] == nil)
  }

  @Test func createIsAddOnlyAndDuplicateIsBounded() throws {
    let fake = RecordingSecurityClient()
    fake.addStatus = errSecDuplicateItem
    let store = SSHCredentialKeychainStore(service: service, security: fake.client)

    #expect(throws: SSHCredentialKeychainError.duplicateItem) {
      try store.add(id: id, secret: Data("secret".utf8))
    }
    #expect(fake.updates.isEmpty)
  }

  @Test func deletionUsesExactIdentityWithoutRetrieval() throws {
    let fake = RecordingSecurityClient()
    let store = SSHCredentialKeychainStore(service: service, security: fake.client)

    try store.delete(id: id)

    let query = try #require(fake.deleteQueries.first)
    expectExactIdentity(query)
    #expect(Set(query.keys) == Set(baseKeys))
    #expect(fake.copyQueries.isEmpty)
  }

  @Test func automatedHarnessMutationsSuppressAuthenticationUI() throws {
    let fake = RecordingSecurityClient()
    let store = SSHCredentialKeychainStore(
      service: service,
      security: fake.client,
      mutationAuthenticationUI: .fail)

    try store.replace(id: id, secret: Data("replacement".utf8))
    try store.delete(id: id)

    let update = try #require(fake.updates.first)
    let deletion = try #require(fake.deleteQueries.first)
    #expect(update.query[authenticationUIKey] as? String == authenticationUIFail as String)
    #expect(deletion[authenticationUIKey] as? String == authenticationUIFail as String)
    #expect(Set(update.query.keys) == Set(baseKeys + [authenticationUIKey]))
    #expect(Set(deletion.keys) == Set(baseKeys + [authenticationUIKey]))
  }

  @Test(arguments: [
    (errSecUserCanceled, SSHCredentialKeychainError.cancelled),
    (errSecAuthFailed, SSHCredentialKeychainError.authenticationDenied),
    (errSecInteractionNotAllowed, SSHCredentialKeychainError.lockedOrUnavailable),
    (errSecNotAvailable, SSHCredentialKeychainError.lockedOrUnavailable),
    (errSecItemNotFound, SSHCredentialKeychainError.itemMissing),
    (errSecDuplicateItem, SSHCredentialKeychainError.duplicateItem),
    (OSStatus(-123_456), SSHCredentialKeychainError.failed),
  ])
  func statusesMapToBoundedErrors(status: OSStatus, expected: SSHCredentialKeychainError) throws {
    let fake = RecordingSecurityClient()
    fake.copyStatus = status
    let store = SSHCredentialKeychainStore(service: service, security: fake.client)

    #expect(throws: expected) { try store.retrieve(id: id) }
    let description = String(describing: expected)
    #expect(!description.contains(String(status)))
    #expect(!description.contains(service))
    #expect(!description.contains(id.rawValue.uuidString))
  }

  private func expectExactIdentity(_ query: [CFString: Any]) {
    #expect(query[kSecClass] as? String == kSecClassGenericPassword as String)
    #expect(query[kSecAttrService] as? String == service)
    #expect(query[kSecAttrAccount] as? String == id.rawValue.uuidString.lowercased())
    #expect(query[kSecUseDataProtectionKeychain] as? Bool == true)
    #expect(query[kSecAttrSynchronizable] as? Bool == false)
  }

  private func expectNoPresentationMetadata(_ query: [CFString: Any]) {
    #expect(query[kSecAttrLabel] == nil)
    #expect(query[kSecAttrComment] == nil)
    #expect(query[kSecAttrDescription] == nil)
  }

  private var baseKeys: [CFString] {
    [
      kSecClass, kSecAttrService, kSecAttrAccount, kSecUseDataProtectionKeychain,
      kSecAttrSynchronizable,
    ]
  }

  private var authenticationUIKey: CFString { "u_AuthUI" as CFString }
  private var authenticationUIFail: CFString { "u_AuthUIF" as CFString }
}

private final class RecordingAccessControlFactory: @unchecked Sendable {
  let sentinel = "strict-access-control"
  var accessibilities: [CFTypeRef] = []
  var flags: [SecAccessControlCreateFlags] = []

  lazy var factory: SSHCredentialAccessControlFactory = { [unowned self] accessibility, flags in
    accessibilities.append(accessibility)
    self.flags.append(flags)
    return sentinel
  }
}

private final class RecordingSecurityClient: @unchecked Sendable {
  struct Update {
    let query: [CFString: Any]
    let attributes: [CFString: Any]
  }

  var addStatus = errSecSuccess
  var copyStatus = errSecSuccess
  var updateStatus = errSecSuccess
  var deleteStatus = errSecSuccess
  var copyResult: Any?
  var addQueries: [[CFString: Any]] = []
  var copyQueries: [[CFString: Any]] = []
  var updates: [Update] = []
  var deleteQueries: [[CFString: Any]] = []
  lazy var client = SSHCredentialSecurityClient(
    add: { [unowned self] query in
      addQueries.append(query)
      return addStatus
    },
    copyMatching: { [unowned self] query in
      copyQueries.append(query)
      return (copyStatus, copyResult)
    },
    update: { [unowned self] query, attributes in
      updates.append(Update(query: query, attributes: attributes))
      return updateStatus
    },
    delete: { [unowned self] query in
      deleteQueries.append(query)
      return deleteStatus
    })
}
