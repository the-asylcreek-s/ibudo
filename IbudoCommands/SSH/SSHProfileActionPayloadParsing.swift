import Foundation
import IbudoCore

extension SSHProfileActionHandlers {
  static func actionProfileID(from request: ActionRequest) throws -> UUID {
    guard case .string(let raw) = request.payload["profile_id"], let id = UUID(uuidString: raw)
    else { throw SSHProfileActionPayloadError.invalidProfileID }
    return id
  }

  static func actionRevision(from request: ActionRequest) throws -> SSHProfileRevision {
    guard case .string(let raw) = request.payload["expected_revision"],
      !raw.isEmpty,
      raw.utf8.allSatisfy({ (48...57).contains($0) }),
      let value = UInt64(raw),
      value > 0,
      value <= UInt64(Int64.max),
      String(value) == raw
    else { throw SSHProfileActionPayloadError.invalidRevision }
    return try SSHProfileRevision(value)
  }

  static func actionRecoveryToken(from request: ActionRequest) throws
    -> SSHProfileRecoveryToken
  {
    guard case .string(let raw) = request.payload["recovery_token"] else {
      throw SSHProfileActionPayloadError.invalidRecoveryToken
    }
    do {
      return try SSHProfileRecoveryToken(encodedValue: raw)
    } catch {
      throw SSHProfileActionPayloadError.invalidRecoveryToken
    }
  }

  static func actionDraft(from request: ActionRequest) throws -> SSHProfileEditableDraft {
    guard case .string(let raw) = request.payload["draft"] else {
      throw SSHProfileActionDraftCodecError.malformed
    }
    return try SSHProfileActionDraftCodec.decode(raw)
  }

  static func actionFavorite(from request: ActionRequest) throws -> Bool {
    guard case .bool(let value) = request.payload["is_favorite"] else {
      throw SSHProfileActionPayloadError.invalidFavorite
    }
    return value
  }

  static func actionCredentialPurpose(from request: ActionRequest) throws -> SSHCredentialPurpose {
    guard case .string(let raw) = request.payload["purpose"],
      raw.utf8.count <= SSHCredentialLimits.maxPurposeRawUTF8ByteCount,
      let purpose = SSHCredentialPurpose(rawValue: raw)
    else { throw SSHProfileActionPayloadError.invalidCredentialPurpose }
    return purpose
  }

  static func deleteTarget(from request: ActionRequest) throws -> DeleteTarget {
    switch (request.payload["expected_revision"], request.payload["invalid_row_token"]) {
    case (.some, nil):
      return .valid(try actionRevision(from: request))
    case (nil, .string(let raw)):
      do {
        return .invalid(try SSHInvalidProfileDeletionToken(encodedValue: raw))
      } catch {
        throw SSHProfileActionPayloadError.invalidDeleteTarget
      }
    case (nil, .some), (.some, .some), (nil, nil):
      throw SSHProfileActionPayloadError.invalidDeleteTarget
    }
  }

  static func draft(from profile: SSHProfile) throws -> SSHProfileEditableDraft {
    try SSHProfileEditableDraft(
      displayName: profile.displayName,
      address: profile.address,
      username: profile.username,
      port: profile.port,
      identityFilePaths: profile.identityFileReferences.map(\.path),
      tags: profile.tags,
      isFavorite: profile.isFavorite,
      identitiesOnly: profile.supportedOptions.identitiesOnly,
      addKeysToAgent: profile.supportedOptions.addKeysToAgent,
      setEnv: profile.supportedOptions.setEnv,
      permitLocalCommand: profile.supportedOptions.permitLocalCommand,
      localCommand: profile.supportedOptions.localCommand,
      proxyCommand: profile.supportedOptions.proxyCommand,
      connectTimeout: profile.supportedOptions.connectTimeout,
      strictHostKeyChecking: profile.supportedOptions.strictHostKeyChecking,
      userKnownHostsFile: profile.supportedOptions.userKnownHostsFile,
      logLevel: profile.supportedOptions.logLevel
    )
  }
}

enum SSHProfileActionPayloadError: Error {
  case invalidProfileID
  case invalidRevision
  case invalidRecoveryToken
  case invalidDeleteTarget
  case invalidFavorite
  case invalidCredentialPurpose
}
