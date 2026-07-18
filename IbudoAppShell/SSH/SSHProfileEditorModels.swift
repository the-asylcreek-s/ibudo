import Foundation
import IbudoCommands
import IbudoCore
import Observation

public enum SSHProfileEditorOperation: Equatable, Sendable {
  case create
  case edit(
    profileID: UUID,
    expectedRevision: SSHProfileRevision,
    sourceProvenance: SSHProfileSourceProvenance?
  )
  case recovery(
    profileID: UUID,
    token: SSHProfileRecoveryToken,
    fieldMarkers: [SSHProfileRecoveryFieldMarker],
    sourceProvenance: SSHProfileSourceProvenance?
  )
}

public enum SSHProfileEditorMoveDirection: Equatable, Sendable {
  case up
  case down
}

public struct SSHProfileEnvironmentForm: Equatable, Sendable, Identifiable {
  public let id: UUID
  public var name: String
  public var value: String

  public init(id: UUID = UUID(), name: String = "", value: String = "") {
    self.id = id
    self.name = name
    self.value = value
  }
}

struct SSHProfileStringForm: Equatable, Sendable, Identifiable {
  let id: UUID
  var value: String

  init(id: UUID = UUID(), value: String = "") {
    self.id = id
    self.value = value
  }
}

public struct SSHProfileEditorForm: Equatable, Sendable {
  public var displayName: String
  public var address: String
  public var username: String
  public var port: String
  var identityFileRows: [SSHProfileStringForm]
  var tagRows: [SSHProfileStringForm]
  public var isFavorite: Bool
  public var identitiesOnly: SSHYesNo?
  public var addKeysToAgent: SSHAddKeysToAgentValue?
  public var setEnv: [SSHProfileEnvironmentForm]
  public var permitLocalCommand: SSHYesNo?
  public var localCommand: String

  public var identityFilePaths: [String] {
    get { identityFileRows.map(\.value) }
    set { identityFileRows = newValue.map { SSHProfileStringForm(value: $0) } }
  }

  public var tags: [String] {
    get { tagRows.map(\.value) }
    set { tagRows = newValue.map { SSHProfileStringForm(value: $0) } }
  }

  public init(
    displayName: String = "",
    address: String = "",
    username: String = "",
    port: String = "22",
    identityFilePaths: [String] = [],
    tags: [String] = [],
    isFavorite: Bool = false,
    identitiesOnly: SSHYesNo? = nil,
    addKeysToAgent: SSHAddKeysToAgentValue? = nil,
    setEnv: [SSHProfileEnvironmentForm] = [],
    permitLocalCommand: SSHYesNo? = nil,
    localCommand: String = ""
  ) {
    self.displayName = displayName
    self.address = address
    self.username = username
    self.port = port
    identityFileRows = identityFilePaths.map { SSHProfileStringForm(value: $0) }
    tagRows = tags.map { SSHProfileStringForm(value: $0) }
    self.isFavorite = isFavorite
    self.identitiesOnly = identitiesOnly
    self.addKeysToAgent = addKeysToAgent
    self.setEnv = setEnv
    self.permitLocalCommand = permitLocalCommand
    self.localCommand = localCommand
  }

  public init(draft: SSHProfileEditableDraft) {
    displayName = draft.displayName
    address = draft.address
    username = draft.username ?? ""
    port = draft.port.map(String.init) ?? "22"
    identityFileRows = draft.identityFilePaths.map { SSHProfileStringForm(value: $0) }
    tagRows = draft.tags.map { SSHProfileStringForm(value: $0) }
    isFavorite = draft.isFavorite
    identitiesOnly = draft.identitiesOnly
    addKeysToAgent = draft.addKeysToAgent
    setEnv = draft.setEnv.map { SSHProfileEnvironmentForm(name: $0.name, value: $0.value) }
    permitLocalCommand = draft.permitLocalCommand
    localCommand = draft.localCommand ?? ""
  }

  public init(recoveryValues values: SSHProfileRecoveryEditorValues) {
    self.init(
      displayName: values.displayName ?? "",
      address: values.address ?? "",
      username: values.username ?? "",
      port: values.port.map(String.init) ?? "22",
      identityFilePaths: values.identityFilePaths ?? [],
      tags: values.tags ?? [],
      isFavorite: values.isFavorite ?? false,
      identitiesOnly: values.identitiesOnly,
      addKeysToAgent: values.addKeysToAgent,
      setEnv: (values.setEnv ?? []).map {
        SSHProfileEnvironmentForm(name: $0.name, value: $0.value)
      },
      permitLocalCommand: values.permitLocalCommand,
      localCommand: values.localCommand ?? ""
    )
  }

  public func validatedDraft() throws -> SSHProfileEditableDraft {
    guard !username.isEmpty else {
      throw SSHProfileValidationError.invalidUsername
    }
    guard let parsedPort = UInt16(port), parsedPort > 0 else {
      throw SSHProfileValidationError.invalidPort
    }
    return try SSHProfileEditableDraft(
      displayName: displayName,
      address: address,
      username: username,
      port: parsedPort,
      identityFilePaths: identityFilePaths,
      tags: tags,
      isFavorite: isFavorite,
      identitiesOnly: identitiesOnly,
      addKeysToAgent: addKeysToAgent,
      setEnv: try setEnv.map { try SSHEnvironmentAssignment(name: $0.name, value: $0.value) },
      permitLocalCommand: permitLocalCommand,
      localCommand: localCommand.isEmpty ? nil : localCommand
    )
  }
}

@MainActor
@Observable
public final class SSHProfileEditorState {
  public let operation: SSHProfileEditorOperation
  public var form: SSHProfileEditorForm
  public var failureMessage: String?

  public init(operation: SSHProfileEditorOperation, draft: SSHProfileEditableDraft) {
    self.operation = operation
    self.form = SSHProfileEditorForm(draft: draft)
  }

  public init(operation: SSHProfileEditorOperation, form: SSHProfileEditorForm) {
    self.operation = operation
    self.form = form
  }

  public var fieldErrors: [SSHProfileEditableField: String] {
    if let collectionError = collectionFieldError {
      return [collectionError.field: collectionError.message]
    }
    do {
      _ = try form.validatedDraft()
      return [:]
    } catch let error as SSHProfileValidationError {
      return [Self.field(for: error): Self.message(for: error)]
    } catch {
      return [.address: "Review the profile fields."]
    }
  }

  public var isValid: Bool {
    (try? form.validatedDraft()) != nil
  }

  public func actionRequest() throws -> ActionRequest {
    let encodedDraft = try SSHProfileActionDraftPayload.encode(form.validatedDraft())
    switch operation {
    case .create:
      return ActionRequest(id: "ssh.create_profile", payload: ["draft": .string(encodedDraft)])
    case .edit(let profileID, let expectedRevision, _):
      return ActionRequest(
        id: "ssh.update_profile",
        payload: [
          "profile_id": .string(profileID.uuidString),
          "expected_revision": .string(String(expectedRevision.rawValue)),
          "draft": .string(encodedDraft),
        ]
      )
    case .recovery(let profileID, let token, _, _):
      return ActionRequest(
        id: "ssh.recover_profile",
        payload: [
          "profile_id": .string(profileID.uuidString),
          "recovery_token": .string(token.encodedValue),
          "draft": .string(encodedDraft),
        ]
      )
    }
  }

  public func moveIdentityFilePath(
    at index: Int,
    direction: SSHProfileEditorMoveDirection
  ) {
    Self.move(&form.identityFileRows, at: index, direction: direction)
  }

  public func moveTag(at index: Int, direction: SSHProfileEditorMoveDirection) {
    Self.move(&form.tagRows, at: index, direction: direction)
  }

  public func moveEnvironmentValue(
    at index: Int,
    direction: SSHProfileEditorMoveDirection
  ) {
    Self.move(&form.setEnv, at: index, direction: direction)
  }

  public var sourceProvenance: SSHProfileSourceProvenance? {
    switch operation {
    case .create:
      return nil
    case .edit(_, _, let provenance), .recovery(_, _, _, let provenance):
      return provenance
    }
  }

  public var recoveryFieldMarkers: [SSHProfileRecoveryFieldMarker] {
    guard case .recovery(_, _, let markers, _) = operation else { return [] }
    return markers
  }

  private static func field(for error: SSHProfileValidationError) -> SSHProfileEditableField {
    switch error {
    case .emptyDisplayName: .displayName
    case .emptyAddress: .address
    case .invalidUsername: .username
    case .invalidPort: .port
    case .invalidIdentityFilePath, .invalidAuthenticationMode: .identityFilePaths
    case .invalidEnvironmentAssignment: .setEnv
    case .invalidLocalCommandPolicy: .localCommand
    case .valueTooLong, .tooManyValues: .tags
    default: .address
    }
  }

  private var collectionFieldError: (field: SSHProfileEditableField, message: String)? {
    if form.identityFilePaths.count > SSHProfileLimits.maxIdentityReferences {
      return (
        .identityFilePaths, "Use at most \(SSHProfileLimits.maxIdentityReferences) identity files."
      )
    }
    if form.setEnv.count > SSHProfileLimits.maxSetEnvEntries {
      return (.setEnv, "Use at most \(SSHProfileLimits.maxSetEnvEntries) environment values.")
    }
    if form.tags.count > SSHProfileLimits.maxTags {
      return (.tags, "Use at most \(SSHProfileLimits.maxTags) tags.")
    }
    return nil
  }

  private static func move<Value>(
    _ values: inout [Value],
    at index: Int,
    direction: SSHProfileEditorMoveDirection
  ) {
    let destination = direction == .up ? index - 1 : index + 1
    guard values.indices.contains(index), values.indices.contains(destination) else { return }
    values.swapAt(index, destination)
  }

  private static func message(for error: SSHProfileValidationError) -> String {
    switch error {
    case .emptyDisplayName: "Enter a display name."
    case .emptyAddress: "Enter a host address."
    case .invalidUsername: "Enter a valid SSH username."
    case .invalidPort: "Enter a port from 1 through 65535."
    case .invalidIdentityFilePath: "Review the identity-file paths."
    case .invalidEnvironmentAssignment: "Review the environment names and values."
    case .invalidLocalCommandPolicy: "Enable PermitLocalCommand or remove LocalCommand."
    default: "Review this field."
    }
  }
}

public enum SSHProfilesPanelActionRequests {
  public static func connect(_ profileID: UUID) -> ActionRequest {
    ActionRequest(
      id: "ssh.connect_profile",
      payload: ["profile_id": .string(profileID.uuidString)]
    )
  }

  public static func edit(_ profileID: UUID) -> ActionRequest {
    ActionRequest(id: "ssh.edit_profile", payload: ["profile_id": .string(profileID.uuidString)])
  }

  public static func duplicate(_ profile: SSHProfile) -> ActionRequest {
    revisionRequest(id: "ssh.duplicate_profile", profile: profile)
  }

  public static func delete(_ profile: SSHProfile) -> ActionRequest {
    revisionRequest(id: "ssh.delete_profile", profile: profile)
  }

  public static func favorite(_ profile: SSHProfile, isFavorite: Bool) -> ActionRequest {
    var payload = revisionPayload(profile)
    payload["is_favorite"] = .bool(isFavorite)
    return ActionRequest(id: "ssh.set_profile_favorite", payload: payload)
  }

  public static func deleteInvalid(
    profileID: UUID,
    token: SSHInvalidProfileDeletionToken
  ) -> ActionRequest {
    ActionRequest(
      id: "ssh.delete_profile",
      payload: [
        "profile_id": .string(profileID.uuidString),
        "invalid_row_token": .string(token.encodedValue),
      ]
    )
  }

  private static func revisionRequest(id: ActionID, profile: SSHProfile) -> ActionRequest {
    ActionRequest(id: id, payload: revisionPayload(profile))
  }

  private static func revisionPayload(_ profile: SSHProfile) -> [String: ActionPayload] {
    [
      "profile_id": .string(profile.id.uuidString),
      "expected_revision": .string(String(profile.profileRevision)),
    ]
  }
}
