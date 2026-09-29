import Foundation
import IbudoCore

public enum SSHProfileActionDraftPayload {
  public static func encode(_ draft: SSHProfileEditableDraft) throws -> String {
    try SSHProfileActionDraftCodec.encode(draft)
  }
}

enum SSHProfileActionDraftCodecError: String, Error {
  case encodedDraftTooLarge = "ssh_draft_too_large"
  case malformed = "ssh_invalid_draft"
  case unsupportedVersion = "ssh_unsupported_draft_version"
  case unknownField = "ssh_unknown_draft_field"
}

enum SSHProfileActionDraftCodec {
  private static let envelopeKeys: Set<String> = ["version", "draft"]
  private static let draftKeys: Set<String> = [
    "display_name",
    "address",
    "username",
    "port",
    "identity_file_paths",
    "tags",
    "is_favorite",
    "identities_only",
    "add_keys_to_agent",
    "set_env",
    "permit_local_command",
    "local_command",
    "proxy_command", "connect_timeout", "strict_host_key_checking", "user_known_hosts_file", "log_level",
  ]
  private static let environmentKeys: Set<String> = ["name", "value"]

  static func encode(_ draft: SSHProfileEditableDraft) throws -> String {
    let object: [String: Any] = [
      "version": 1,
      "draft": [
        "display_name": draft.displayName,
        "address": draft.address,
        "username": draft.username ?? NSNull(),
        "port": draft.port.map { Int($0) } ?? NSNull(),
        "identity_file_paths": draft.identityFilePaths,
        "tags": draft.tags,
        "is_favorite": draft.isFavorite,
        "identities_only": draft.identitiesOnly?.rawValue ?? NSNull(),
        "add_keys_to_agent": draft.addKeysToAgent?.rawValue ?? NSNull(),
        "set_env": draft.setEnv.map { ["name": $0.name, "value": $0.value] },
        "permit_local_command": draft.permitLocalCommand?.rawValue ?? NSNull(),
        "local_command": draft.localCommand ?? NSNull(),
        "proxy_command": draft.proxyCommand ?? NSNull(),
        "connect_timeout": draft.connectTimeout.map { Int($0) } ?? NSNull(),
        "strict_host_key_checking": draft.strictHostKeyChecking?.rawValue ?? NSNull(),
        "user_known_hosts_file": draft.userKnownHostsFile ?? NSNull(),
        "log_level": draft.logLevel?.rawValue ?? NSNull(),
      ] as [String: Any],
    ]
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    guard data.count <= SSHProfileEditingLimits.maxEncodedDraftByteCount else {
      throw SSHProfileActionDraftCodecError.encodedDraftTooLarge
    }
    return String(decoding: data, as: UTF8.self)
  }

  static func decode(_ raw: String) throws -> SSHProfileEditableDraft {
    guard raw.utf8.count <= SSHProfileEditingLimits.maxEncodedDraftByteCount else {
      throw SSHProfileActionDraftCodecError.encodedDraftTooLarge
    }
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: Data(raw.utf8), options: [])
    } catch {
      throw SSHProfileActionDraftCodecError.malformed
    }
    guard let envelope = object as? [String: Any] else {
      throw SSHProfileActionDraftCodecError.malformed
    }
    try requireKnownKeys(envelope, allowed: envelopeKeys)
    guard let version = integer(envelope["version"]), version == 1 else {
      if integer(envelope["version"]) != nil {
        throw SSHProfileActionDraftCodecError.unsupportedVersion
      }
      throw SSHProfileActionDraftCodecError.malformed
    }
    guard let draft = envelope["draft"] as? [String: Any] else {
      throw SSHProfileActionDraftCodecError.malformed
    }
    try requireKnownKeys(draft, allowed: draftKeys)

    do {
      return try SSHProfileEditableDraft(
        displayName: try requiredString("display_name", in: draft),
        address: try requiredString("address", in: draft),
        username: try optionalString("username", in: draft),
        port: try optionalPort(in: draft),
        identityFilePaths: try strings(
          "identity_file_paths",
          in: draft,
          maxCount: SSHProfileLimits.maxIdentityReferences
        ),
        tags: try strings("tags", in: draft, maxCount: SSHProfileLimits.maxTags),
        isFavorite: try requiredBool("is_favorite", in: draft),
        identitiesOnly: try optionalEnum("identities_only", in: draft, as: SSHYesNo.self),
        addKeysToAgent: try optionalEnum(
          "add_keys_to_agent",
          in: draft,
          as: SSHAddKeysToAgentValue.self
        ),
        setEnv: try environmentAssignments(in: draft),
        permitLocalCommand: try optionalEnum(
          "permit_local_command",
          in: draft,
          as: SSHYesNo.self
        ),
        localCommand: try optionalString("local_command", in: draft),
        proxyCommand: try optionalString("proxy_command", in: draft),
        connectTimeout: try optionalConnectTimeout(in: draft),
        strictHostKeyChecking: try optionalEnum("strict_host_key_checking", in: draft, as: SSHStrictHostKeyChecking.self),
        userKnownHostsFile: try optionalString("user_known_hosts_file", in: draft),
        logLevel: try optionalEnum("log_level", in: draft, as: SSHLogLevel.self)
      )
    } catch let error as SSHProfileActionDraftCodecError {
      throw error
    } catch {
      throw SSHProfileActionDraftCodecError.malformed
    }
  }

  private static func requireKnownKeys(
    _ object: [String: Any],
    allowed: Set<String>
  ) throws {
    guard Set(object.keys).isSubset(of: allowed) else {
      throw SSHProfileActionDraftCodecError.unknownField
    }
  }

  private static func requiredString(
    _ key: String,
    in object: [String: Any]
  ) throws -> String {
    guard let value = object[key] as? String else {
      throw SSHProfileActionDraftCodecError.malformed
    }
    return value
  }

  private static func optionalString(
    _ key: String,
    in object: [String: Any]
  ) throws -> String? {
    guard let value = object[key] else { return nil }
    if value is NSNull { return nil }
    guard let value = value as? String else {
      throw SSHProfileActionDraftCodecError.malformed
    }
    return value
  }

  private static func requiredBool(
    _ key: String,
    in object: [String: Any]
  ) throws -> Bool {
    guard let value = object[key] as? NSNumber, isBoolean(value) else {
      throw SSHProfileActionDraftCodecError.malformed
    }
    return value.boolValue
  }

  private static func optionalPort(in object: [String: Any]) throws -> UInt16? {
    guard let value = object["port"] else { return nil }
    if value is NSNull { return nil }
    guard let integer = integer(value), let port = UInt16(exactly: integer), port > 0 else {
      throw SSHProfileActionDraftCodecError.malformed
    }
    return port
  }

  private static func optionalConnectTimeout(in object: [String: Any]) throws -> UInt32? {
    guard let value = object["connect_timeout"] else { return nil }
    if value is NSNull { return nil }
    guard let integer = integer(value), let timeout = UInt32(exactly: integer),
      timeout <= SSHProfileLimits.maxConnectTimeout else {
      throw SSHProfileActionDraftCodecError.malformed
    }
    return timeout
  }

  private static func strings(
    _ key: String,
    in object: [String: Any],
    maxCount: Int
  ) throws -> [String] {
    guard let values = object[key] as? [Any], values.count <= maxCount else {
      throw SSHProfileActionDraftCodecError.malformed
    }
    return try values.map {
      guard let value = $0 as? String else {
        throw SSHProfileActionDraftCodecError.malformed
      }
      return value
    }
  }

  private static func environmentAssignments(
    in object: [String: Any]
  ) throws -> [SSHEnvironmentAssignment] {
    guard
      let values = object["set_env"] as? [Any],
      values.count <= SSHProfileLimits.maxSetEnvEntries
    else {
      throw SSHProfileActionDraftCodecError.malformed
    }
    return try values.map { value in
      guard let assignment = value as? [String: Any] else {
        throw SSHProfileActionDraftCodecError.malformed
      }
      try requireKnownKeys(assignment, allowed: environmentKeys)
      return try SSHEnvironmentAssignment(
        name: requiredString("name", in: assignment),
        value: requiredString("value", in: assignment)
      )
    }
  }

  private static func optionalEnum<Value>(
    _ key: String,
    in object: [String: Any],
    as type: Value.Type
  ) throws -> Value? where Value: RawRepresentable, Value.RawValue == String {
    guard let raw = try optionalString(key, in: object) else { return nil }
    guard let value = Value(rawValue: raw) else {
      throw SSHProfileActionDraftCodecError.malformed
    }
    return value
  }

  private static func integer(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber, !isBoolean(number) else { return nil }
    let double = number.doubleValue
    guard double.isFinite, let integer = Int(exactly: double) else { return nil }
    return integer
  }

  private static func isBoolean(_ number: NSNumber) -> Bool {
    String(cString: number.objCType) == "c"
  }
}
