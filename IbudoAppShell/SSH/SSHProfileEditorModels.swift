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

extension SSHProfileEditorOperation {
  fileprivate var supportsCredentials: Bool {
    if case .recovery = self { return false }
    return true
  }
}

extension Array where Element == SSHProfileCredentialLink {
  fileprivate var administratorUsesLogin: Bool {
    guard
      let login = first(where: { $0.purpose == .loginPassword }),
      let administrator = first(where: { $0.purpose == .administratorPassword })
    else { return false }
    return login.credentialID == administrator.credentialID
  }
}

public enum SSHProfileEditorMoveDirection: Equatable, Sendable {
  case up
  case down
}

public enum SSHProfileEditorCredentialSaveOperation: Sendable, Equatable {
  case create(draft: SSHProfileEditableDraft)
  case update(
    profileID: UUID,
    expectedRevision: SSHProfileRevision,
    draft: SSHProfileEditableDraft)
}

public struct SSHProfileEditorCredentialSaveRequest: Sendable, Equatable {
  public let operation: SSHProfileEditorCredentialSaveOperation
  public let credentials: SSHCredentialCoordinationRequest
  public let administratorUsesLogin: Bool

  public init(
    operation: SSHProfileEditorCredentialSaveOperation,
    credentials: SSHCredentialCoordinationRequest,
    administratorUsesLogin: Bool = false
  ) {
    self.operation = operation
    self.credentials = credentials
    self.administratorUsesLogin = administratorUsesLogin
  }

  public var authorizationSnapshot: SSHCredentialSaveAuthorizationSnapshot {
    switch operation {
    case .create(let draft):
      .create(actionID: "ssh.create_profile", draft: draft)
    case .update(let profileID, let expectedRevision, let draft):
      .update(
        actionID: "ssh.update_profile",
        profileID: profileID,
        expectedRevision: expectedRevision,
        draft: draft)
    }
  }
}

public struct SSHProfileEditorCredentialSaveResult: Sendable, Equatable {
  public let coordinationResult: SSHCredentialCoordinationResult
  public let authoritativeProfile: SSHProfile?

  public init(
    coordinationResult: SSHCredentialCoordinationResult,
    authoritativeProfile: SSHProfile?
  ) {
    self.coordinationResult = coordinationResult
    self.authoritativeProfile = authoritativeProfile
  }
}

struct SSHProfileEditorSaveDraftSnapshot {
  let form: SSHProfileEditorForm
  let credentials: SSHCredentialProfileEditorSaveSnapshot?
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
  public var proxyCommand: String
  public var connectTimeout: String
  public var strictHostKeyChecking: SSHStrictHostKeyChecking?
  public var userKnownHostsFile: String
  public var logLevel: SSHLogLevel?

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
    port: String = "",
    identityFilePaths: [String] = [],
    tags: [String] = [],
    isFavorite: Bool = false,
    identitiesOnly: SSHYesNo? = nil,
    addKeysToAgent: SSHAddKeysToAgentValue? = nil,
    setEnv: [SSHProfileEnvironmentForm] = [],
    permitLocalCommand: SSHYesNo? = nil,
    localCommand: String = "",
    proxyCommand: String = "",
    connectTimeout: String = "",
    strictHostKeyChecking: SSHStrictHostKeyChecking? = nil,
    userKnownHostsFile: String = "",
    logLevel: SSHLogLevel? = nil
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
    self.proxyCommand = proxyCommand
    self.connectTimeout = connectTimeout
    self.strictHostKeyChecking = strictHostKeyChecking
    self.userKnownHostsFile = userKnownHostsFile
    self.logLevel = logLevel
  }

  public init(draft: SSHProfileEditableDraft) {
    displayName = draft.displayName
    address = draft.address
    username = draft.username ?? ""
    port = draft.port.map(String.init) ?? ""
    identityFileRows = draft.identityFilePaths.map { SSHProfileStringForm(value: $0) }
    tagRows = draft.tags.map { SSHProfileStringForm(value: $0) }
    isFavorite = draft.isFavorite
    identitiesOnly = draft.identitiesOnly
    addKeysToAgent = draft.addKeysToAgent
    setEnv = draft.setEnv.map { SSHProfileEnvironmentForm(name: $0.name, value: $0.value) }
    permitLocalCommand = draft.permitLocalCommand
    localCommand = draft.localCommand ?? ""
    proxyCommand = draft.proxyCommand ?? ""
    connectTimeout = draft.connectTimeout.map(String.init) ?? ""
    strictHostKeyChecking = draft.strictHostKeyChecking
    userKnownHostsFile = draft.userKnownHostsFile ?? ""
    logLevel = draft.logLevel
  }

  public init(profile: SSHProfile) {
    displayName = profile.displayName
    address = profile.address
    username = profile.username ?? ""
    port = profile.port.map(String.init) ?? ""
    identityFileRows = profile.identityFileReferences.map {
      SSHProfileStringForm(value: $0.path)
    }
    tagRows = profile.tags.map { SSHProfileStringForm(value: $0) }
    isFavorite = profile.isFavorite
    identitiesOnly = profile.supportedOptions.identitiesOnly
    addKeysToAgent = profile.supportedOptions.addKeysToAgent
    setEnv = profile.supportedOptions.setEnv.map {
      SSHProfileEnvironmentForm(name: $0.name, value: $0.value)
    }
    permitLocalCommand = profile.supportedOptions.permitLocalCommand
    localCommand = profile.supportedOptions.localCommand ?? ""
    proxyCommand = profile.supportedOptions.proxyCommand ?? ""
    connectTimeout = profile.supportedOptions.connectTimeout.map(String.init) ?? ""
    strictHostKeyChecking = profile.supportedOptions.strictHostKeyChecking
    userKnownHostsFile = profile.supportedOptions.userKnownHostsFile ?? ""
    logLevel = profile.supportedOptions.logLevel
  }

  public init(recoveryValues values: SSHProfileRecoveryEditorValues) {
    self.init(
      displayName: values.displayName ?? "",
      address: values.address ?? "",
      username: values.username ?? "",
      port: values.port.map(String.init) ?? "",
      identityFilePaths: values.identityFilePaths ?? [],
      tags: values.tags ?? [],
      isFavorite: values.isFavorite ?? false,
      identitiesOnly: values.identitiesOnly,
      addKeysToAgent: values.addKeysToAgent,
      setEnv: (values.setEnv ?? []).map {
        SSHProfileEnvironmentForm(name: $0.name, value: $0.value)
      },
      permitLocalCommand: values.permitLocalCommand,
      localCommand: values.localCommand ?? "",
      proxyCommand: values.proxyCommand ?? "",
      connectTimeout: values.connectTimeout.map(String.init) ?? "",
      strictHostKeyChecking: values.strictHostKeyChecking,
      userKnownHostsFile: values.userKnownHostsFile ?? "",
      logLevel: values.logLevel
    )
  }

  public func validatedDraft() throws -> SSHProfileEditableDraft {
    guard port.isEmpty || (UInt16(port).map { $0 > 0 } == true) else {
      throw SSHProfileValidationError.invalidPort
    }
    let parsedPort = port.isEmpty ? nil : UInt16(port)
    let parsedTimeout: UInt32?
    if connectTimeout.isEmpty {
      parsedTimeout = nil
    } else {
      guard let value = UInt32(connectTimeout), value <= SSHProfileLimits.maxConnectTimeout else {
        throw SSHProfileValidationError.invalidSupportedOption
      }
      parsedTimeout = value
    }
    return try SSHProfileEditableDraft(
      displayName: displayName,
      address: address,
      username: username.isEmpty ? nil : username,
      port: parsedPort,
      identityFilePaths: identityFilePaths,
      tags: tags,
      isFavorite: isFavorite,
      identitiesOnly: identitiesOnly,
      addKeysToAgent: addKeysToAgent,
      setEnv: try setEnv.map { try SSHEnvironmentAssignment(name: $0.name, value: $0.value) },
      permitLocalCommand: permitLocalCommand,
      localCommand: localCommand.isEmpty ? nil : localCommand,
      proxyCommand: proxyCommand.isEmpty ? nil : proxyCommand,
      connectTimeout: parsedTimeout,
      strictHostKeyChecking: strictHostKeyChecking,
      userKnownHostsFile: userKnownHostsFile.isEmpty ? nil : userKnownHostsFile,
      logLevel: logLevel
    )
  }
}

@MainActor
@Observable
public final class SSHProfileEditorState {
  public struct Submission: Equatable, Sendable {
    public let editorID: UUID
    public let generation: Int
  }

  public let editorID = UUID()
  public private(set) var operation: SSHProfileEditorOperation
  public private(set) var authorizationCurrentDraft: SSHProfileEditableDraft?
  public let configuredCredentials: [SSHCredentialPurpose: SSHCredentialPresentation]
  public let credentials: SSHCredentialProfileEditorState?
  public var form: SSHProfileEditorForm {
    didSet {
      registerFormChange()
    }
  }
  public var failureMessage: String?
  public private(set) var generation = 0
  public private(set) var credentialSaveRebaseUnavailable = false
  @ObservationIgnored private var formChangeInvalidation: @MainActor () -> Void

  public init(
    operation: SSHProfileEditorOperation,
    draft: SSHProfileEditableDraft,
    configuredCredentials: [SSHCredentialPurpose: SSHCredentialPresentation] = [:],
    administratorUsesLogin: Bool = false,
    allowsCredentials: Bool = true
  ) {
    self.operation = operation
    authorizationCurrentDraft = draft
    self.configuredCredentials = configuredCredentials
    credentials =
      allowsCredentials && operation.supportsCredentials
      ? SSHCredentialProfileEditorState(
        configuredCredentials: configuredCredentials,
        administratorUsesLogin: administratorUsesLogin)
      : nil
    formChangeInvalidation = {}
    self.form = SSHProfileEditorForm(draft: draft)
    bindCredentialChanges()
  }

  public init(
    operation: SSHProfileEditorOperation,
    form: SSHProfileEditorForm,
    configuredCredentials: [SSHCredentialPurpose: SSHCredentialPresentation] = [:],
    administratorUsesLogin: Bool = false,
    allowsCredentials: Bool = true
  ) {
    self.operation = operation
    authorizationCurrentDraft = nil
    self.configuredCredentials = configuredCredentials
    credentials =
      allowsCredentials && operation.supportsCredentials
      ? SSHCredentialProfileEditorState(
        configuredCredentials: configuredCredentials,
        administratorUsesLogin: administratorUsesLogin)
      : nil
    formChangeInvalidation = {}
    self.form = form
    bindCredentialChanges()
  }

  public func configureFormChangeInvalidation(
    _ invalidate: @escaping @MainActor () -> Void
  ) {
    formChangeInvalidation = invalidate
  }

  public var submission: Submission {
    Submission(editorID: editorID, generation: generation)
  }

  public var fieldErrors: [SSHProfileEditableField: String] {
    if let collectionError = collectionFieldError {
      return [collectionError.field: collectionError.message]
    }
    if !form.connectTimeout.isEmpty,
      UInt32(form.connectTimeout).map({ $0 <= SSHProfileLimits.maxConnectTimeout }) != true
    {
      return [.connectTimeout: "Enter 0 through \(SSHProfileLimits.maxConnectTimeout) seconds."]
    }
    if !form.proxyCommand.isEmpty,
      (form.proxyCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || form.proxyCommand.count > SSHProfileLimits.maxProxyCommandLength
        || form.proxyCommand.utf8.count > SSHProfileLimits.maxProxyCommandUTF8ByteCount)
    {
      return [.proxyCommand: "Enter a command within \(SSHProfileLimits.maxProxyCommandLength) characters."]
    }
    if !form.userKnownHostsFile.isEmpty,
      (form.userKnownHostsFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || form.userKnownHostsFile.count > SSHProfileLimits.maxKnownHostsPathLength
        || form.userKnownHostsFile.utf8.count > SSHProfileLimits.maxKnownHostsPathUTF8ByteCount)
    {
      return [.userKnownHostsFile: "Enter one known-hosts path within \(SSHProfileLimits.maxKnownHostsPathLength) characters."]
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
    !credentialSaveRebaseUnavailable
      && (try? form.validatedDraft()) != nil && credentials?.isValid != false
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

  public func credentialSaveRequest() throws -> SSHProfileEditorCredentialSaveRequest? {
    guard !credentialSaveRebaseUnavailable else { return nil }
    let draft = try form.validatedDraft()
    let credentialRequest =
      try credentials?.coordinationRequest()
      ?? SSHCredentialCoordinationRequest(mutations: [])
    switch operation {
    case .create:
      return SSHProfileEditorCredentialSaveRequest(
        operation: .create(draft: draft),
        credentials: credentialRequest,
        administratorUsesLogin: credentials?.administratorUsesLogin ?? false)
    case .edit(let profileID, let expectedRevision, _):
      return SSHProfileEditorCredentialSaveRequest(
        operation: .update(
          profileID: profileID,
          expectedRevision: expectedRevision,
          draft: draft),
        credentials: credentialRequest,
        administratorUsesLogin: credentials?.administratorUsesLogin ?? false)
    case .recovery:
      return nil
    }
  }

  public func consumeCredentialResult(_ result: SSHCredentialCoordinationResult) {
    credentials?.consume(result)
  }

  func saveDraftSnapshot() -> SSHProfileEditorSaveDraftSnapshot {
    SSHProfileEditorSaveDraftSnapshot(
      form: form,
      credentials: credentials?.saveSnapshot())
  }

  func hasDraftChanges(since submitted: SSHProfileEditorSaveDraftSnapshot) -> Bool {
    guard form == submitted.form else { return true }
    guard let credentials else { return submitted.credentials != nil }
    guard let submittedCredentials = submitted.credentials else { return true }
    return credentials.hasDraftChanges(since: submittedCredentials)
  }

  func rebaseCommittedCredentialSave(
    _ result: SSHCredentialCoordinationResult,
    profile: SSHProfile,
    submitted: SSHProfileEditorSaveDraftSnapshot
  ) throws {
    let revision = try SSHProfileRevision(profile.profileRevision)
    if let submittedCredentials = submitted.credentials {
      credentials?.rebase(
        configuredPurposes: Set(profile.credentialLinks.map(\.purpose)),
        administratorUsesLogin: profile.credentialLinks.administratorUsesLogin,
        result: result,
        submitted: submittedCredentials)
    }
    operation = .edit(
      profileID: profile.id,
      expectedRevision: revision,
      sourceProvenance: profile.sourceProvenance)
    let authoritativeForm = SSHProfileEditorForm(profile: profile)
    authorizationCurrentDraft = try authoritativeForm.validatedDraft()
    if form == submitted.form { form = authoritativeForm }
    credentialSaveRebaseUnavailable = false
  }

  public func rejectCommittedCredentialSaveRetry(
    _ result: SSHCredentialCoordinationResult
  ) {
    credentials?.consume(result)
    credentialSaveRebaseUnavailable = true
    generation &+= 1
    formChangeInvalidation()
  }

  public func clearCredentialDrafts() {
    credentials?.clearDrafts()
  }

  private func bindCredentialChanges() {
    credentials?.configureChange { [weak self] in
      self?.registerFormChange()
    }
  }

  private func registerFormChange() {
    generation &+= 1
    formChangeInvalidation()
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

  public static func deleteCredential(
    _ profile: SSHProfile,
    purpose: SSHCredentialPurpose
  ) -> ActionRequest {
    var payload = revisionPayload(profile)
    payload["purpose"] = .string(purpose.rawValue)
    return ActionRequest(id: "ssh.delete_profile_credential", payload: payload)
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
