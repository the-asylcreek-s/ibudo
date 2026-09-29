import Foundation
import IbudoCore

struct SSHProfilePreservedValues {
  let revision: UInt64
  let credentialLinks: [SSHProfileCredentialLink]
  let provenance: SSHProfileSourceProvenance?
  let createdAt: Date
  let updatedAt: Date
  let lastSuccessfulConnectionAt: Date?
  let lastLaunchAttemptAt: Date?
}

struct SSHProfileRecoveryRawEditor {
  var displayName: String?
  var address: String?
  var username: String?
  var port: UInt16?
  var identityFilePaths: [String]?
  var tags: [String]?
  var isFavorite: Bool?
  var identitiesOnly: SSHYesNo?
  var addKeysToAgent: SSHAddKeysToAgentValue?
  var setEnv: [SSHProfileRecoveryEnvironmentValue]?
  var permitLocalCommand: SSHYesNo?
  var localCommand: String?
  var proxyCommand: String?
  var connectTimeout: UInt32?
  var strictHostKeyChecking: SSHStrictHostKeyChecking?
  var userKnownHostsFile: String?
  var logLevel: SSHLogLevel?
  var markers: [SSHProfileRecoveryFieldMarker]
}

enum SSHProfileRecoveryCodec {
  static func values(from raw: SSHProfileRecoveryRawEditor) throws
    -> SSHProfileRecoveryEditorValues
  {
    var markers = raw.markers
    let displayName = try classifyText(
      raw.displayName,
      field: .displayName,
      invalidReason: .emptyDisplayName,
      isValid: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
      markers: &markers)
    let address = try classifyText(
      raw.address,
      field: .address,
      invalidReason: .emptyAddress,
      isValid: {
        !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
          && !$0.hasPrefix("-")
      },
      markers: &markers)
    let username = try classifyText(
      raw.username,
      field: .username,
      invalidReason: .invalidUsername,
      isValid: {
        !$0.isEmpty
          && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
          && !$0.unicodeScalars.contains {
            CharacterSet.whitespacesAndNewlines.contains($0)
              || CharacterSet.controlCharacters.contains($0)
          }
      },
      markers: &markers)
    let identities = try classifyStrings(
      raw.identityFilePaths,
      field: .identityFilePaths,
      invalidReason: .invalidIdentityFilePath,
      isValid: {
        !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.contains("\0")
      },
      markers: &markers)
    let tags = try classifyStrings(
      raw.tags,
      field: .tags,
      invalidReason: .valueTooLong,
      isValid: {
        !$0.isEmpty
          && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
          && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
      },
      markers: &markers)
    return try SSHProfileRecoveryEditorValues(
      displayName: displayName,
      address: address,
      username: username,
      port: raw.port,
      identityFilePaths: identities,
      tags: tags,
      isFavorite: raw.isFavorite,
      identitiesOnly: raw.identitiesOnly,
      addKeysToAgent: raw.addKeysToAgent,
      setEnv: try classifyEnvironment(raw.setEnv, markers: &markers),
      permitLocalCommand: raw.permitLocalCommand,
      localCommand: try classifyText(
        raw.localCommand,
        field: .localCommand,
        invalidReason: .invalidLocalCommandPolicy,
        isValid: {
          raw.permitLocalCommand == .yes
            && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !$0.contains("\0")
        },
        markers: &markers),
      proxyCommand: try classifyText(raw.proxyCommand, field: .proxyCommand,
        invalidReason: .invalidSupportedOption,
        isValid: { (try? SSHProfileOptions(proxyCommand: $0)) != nil }, markers: &markers),
      connectTimeout: raw.connectTimeout,
      strictHostKeyChecking: raw.strictHostKeyChecking,
      userKnownHostsFile: try classifyText(raw.userKnownHostsFile, field: .userKnownHostsFile,
        invalidReason: .invalidSupportedOption,
        isValid: { (try? SSHProfileOptions(userKnownHostsFile: $0)) != nil }, markers: &markers),
      logLevel: raw.logLevel,
      fieldMarkers: markers)
  }

  static func marker(
    _ field: SSHProfileEditableField,
    disposition: SSHProfileRecoveryFieldDisposition,
    reason: SSHProfileFieldReasonCode
  ) throws -> SSHProfileRecoveryFieldMarker {
    try SSHProfileRecoveryFieldMarker(
      field: field,
      disposition: disposition,
      reasonCodes: [reason])
  }

  private static func classifyText(
    _ value: String?,
    field: SSHProfileEditableField,
    invalidReason: SSHProfileFieldReasonCode,
    isValid: (String) -> Bool,
    markers: inout [SSHProfileRecoveryFieldMarker]
  ) throws -> String? {
    guard let value else { return nil }
    guard !hasUnavailableMarker(field, in: markers) else { return nil }
    if !isValid(value), !markers.contains(where: { $0.field == field }) {
      markers.append(
        try marker(field, disposition: .invalidValueAvailable, reason: invalidReason))
    }
    return value
  }

  private static func classifyStrings(
    _ values: [String]?,
    field: SSHProfileEditableField,
    invalidReason: SSHProfileFieldReasonCode,
    isValid: (String) -> Bool,
    markers: inout [SSHProfileRecoveryFieldMarker]
  ) throws -> [String]? {
    guard let values else { return nil }
    guard !hasUnavailableMarker(field, in: markers) else { return nil }
    if !values.allSatisfy(isValid), !markers.contains(where: { $0.field == field }) {
      markers.append(
        try marker(field, disposition: .invalidValueAvailable, reason: invalidReason))
    }
    return values
  }

  private static func classifyEnvironment(
    _ values: [SSHProfileRecoveryEnvironmentValue]?,
    markers: inout [SSHProfileRecoveryFieldMarker]
  ) throws -> [SSHProfileRecoveryEnvironmentValue]? {
    guard let values else { return nil }
    guard !hasUnavailableMarker(.setEnv, in: markers) else { return nil }
    if !values.allSatisfy({ (try? SSHEnvironmentAssignment(name: $0.name, value: $0.value)) != nil }
    ),
      !markers.contains(where: { $0.field == .setEnv })
    {
      markers.append(
        try marker(
          .setEnv,
          disposition: .invalidValueAvailable,
          reason: .invalidEnvironmentAssignment))
    }
    return values
  }

  private static func hasUnavailableMarker(
    _ field: SSHProfileEditableField,
    in markers: [SSHProfileRecoveryFieldMarker]
  ) -> Bool {
    markers.contains { $0.field == field && $0.disposition == .unavailable }
  }
}
