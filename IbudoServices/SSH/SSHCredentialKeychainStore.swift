import Foundation
import IbudoCore
import Security

public enum SSHCredentialKeychainError: String, Error, Sendable, Equatable {
  case cancelled
  case authenticationDenied = "authentication_denied"
  case lockedOrUnavailable = "locked_or_unavailable"
  case itemMissing = "item_missing"
  case duplicateItem = "duplicate_item"
  case failed
}

struct SSHCredentialSecurityClient: @unchecked Sendable {
  var add: ([CFString: Any]) -> OSStatus
  var copyMatching: ([CFString: Any]) -> (OSStatus, Any?)
  var update: ([CFString: Any], [CFString: Any]) -> OSStatus
  var delete: ([CFString: Any]) -> OSStatus

  static let live = Self(
    add: { query in SecItemAdd(query as CFDictionary, nil) },
    copyMatching: { query in
      var result: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &result)
      return (status, result)
    },
    update: { query, attributes in
      SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    },
    delete: { query in SecItemDelete(query as CFDictionary) })
}

typealias SSHCredentialAccessControlFactory = @Sendable (
  CFString,
  SecAccessControlCreateFlags
) throws -> Any

enum SSHCredentialMutationAuthenticationUI {
  case allow
  case fail
}

public struct SSHCredentialKeychainStore: @unchecked Sendable {
  static let productionService = "com.ibudo.ssh-credential.v1"

  private let service: String
  private let security: SSHCredentialSecurityClient
  private let accessControlFactory: SSHCredentialAccessControlFactory
  private let mutationAuthenticationUI: SSHCredentialMutationAuthenticationUI

  public init() {
    self.init(
      service: Self.productionService,
      security: .live,
      accessControlFactory: Self.liveAccessControl,
      mutationAuthenticationUI: .allow)
  }

  init(
    service: String,
    security: SSHCredentialSecurityClient,
    accessControlFactory: @escaping SSHCredentialAccessControlFactory = Self.liveAccessControl,
    mutationAuthenticationUI: SSHCredentialMutationAuthenticationUI = .allow
  ) {
    self.service = service
    self.security = security
    self.accessControlFactory = accessControlFactory
    self.mutationAuthenticationUI = mutationAuthenticationUI
  }

  public func add(
    id: SSHCredentialID,
    secret: Data
  ) throws {
    var query = identity(id: id)
    query[kSecValueData] = secret
    query[kSecAttrAccessControl] = try fixedAccessControl()
    try requireSuccess(security.add(query))
  }

  public func replace(
    id: SSHCredentialID,
    secret: Data
  ) throws {
    try requireSuccess(
      security.update(mutationIdentity(id: id), [kSecValueData: secret]))
  }

  public func retrieve(id: SSHCredentialID) throws -> Data {
    var query = identity(id: id)
    query[kSecReturnData] = true
    query[kSecMatchLimit] = kSecMatchLimitOne
    let (status, result) = security.copyMatching(query)
    try requireSuccess(status)
    guard let data = result as? Data else {
      throw SSHCredentialKeychainError.failed
    }
    return data
  }

  public func delete(id: SSHCredentialID) throws {
    try requireSuccess(security.delete(mutationIdentity(id: id)))
  }

  private func identity(id: SSHCredentialID) -> [CFString: Any] {
    [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: id.rawValue.uuidString.lowercased(),
      kSecUseDataProtectionKeychain: true,
      kSecAttrSynchronizable: false,
    ]
  }

  private func mutationIdentity(id: SSHCredentialID) -> [CFString: Any] {
    var query = identity(id: id)
    if mutationAuthenticationUI == .fail {
      query[authenticationUIKey] = authenticationUIFail
    }
    return query
  }

  private var authenticationUIKey: CFString { "u_AuthUI" as CFString }
  private var authenticationUIFail: CFString { "u_AuthUIF" as CFString }

  private func fixedAccessControl() throws -> Any {
    try accessControlFactory(
      kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      .userPresence)
  }

  private static func liveAccessControl(
    accessibility: CFString,
    flags: SecAccessControlCreateFlags
  ) throws -> Any {
    var error: Unmanaged<CFError>?
    guard
      let control = SecAccessControlCreateWithFlags(
        nil,
        accessibility,
        flags,
        &error)
    else {
      if let error { error.release() }
      throw SSHCredentialKeychainError.failed
    }
    return control
  }

  private func requireSuccess(_ status: OSStatus) throws {
    guard status == errSecSuccess else {
      throw Self.error(for: status)
    }
  }

  private static func error(for status: OSStatus) -> SSHCredentialKeychainError {
    switch status {
    case errSecUserCanceled:
      .cancelled
    case errSecAuthFailed:
      .authenticationDenied
    case errSecInteractionNotAllowed, errSecNotAvailable:
      .lockedOrUnavailable
    case errSecItemNotFound:
      .itemMissing
    case errSecDuplicateItem:
      .duplicateItem
    default:
      .failed
    }
  }
}
