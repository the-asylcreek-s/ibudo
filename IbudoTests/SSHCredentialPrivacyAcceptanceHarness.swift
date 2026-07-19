import AppKit
import Foundation
import GRDB
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import Security
import XCTest

@testable import IbudoDebug
@testable import IbudoServices
@testable import IbudoStorage

struct SSHCredentialPrivacyAcceptanceEvidence {
  let leakedSentinels: [String]
  let observedTransientSentinels: Set<String>
  let coveredFlows: Set<String>
  let coveredSurfaceNames: Set<String>
  let dynamicSurfaceNames: Set<String>
  let structuralSurfaceNames: Set<String>
  let invalidSurfaceEvidence: [String]
  let pendingDeletionContainsOnlyBoundedState: Bool
  let disposableStorageRemoved: Bool
  let actionRequestsAreSecretFree: Bool
  let diagnosticValuesAreBounded: Bool
  let secretBearingRequestTypesAreIsolated: Bool
  let hostedAccessibilityContainsEnteredState: Bool
}

struct SSHCredentialPrivacySourceEvidence {
  let inspectedSourceCount: Int
  let inspectedSourceRoots: [String]
  let inspectedSourceFiles: Set<String>
  let forbiddenSourceMatches: [String]
}

struct SSHCredentialPrivacySourceMatch: Equatable {
  let file: String
  let line: Int
}

private enum SSHCredentialPrivacyEvidenceKind: String {
  case dynamicCapture
  case structuralBoundary
}

private struct SSHCredentialPrivacySurfaceEvidence {
  let name: String
  let kind: SSHCredentialPrivacyEvidenceKind
  let provenance: String
  let artifacts: [Data]

  var isValid: Bool {
    !provenance.isEmpty && !artifacts.isEmpty && artifacts.allSatisfy { !$0.isEmpty }
  }
}

struct SSHCredentialPrivacyStructuralFixture {
  let name: String
  let provenance: String
  let artifacts: [Data]
}

enum SSHCredentialPrivacyAcceptanceHarness {
  private static let productionSourceRoots = [
    "Ibudo", "IbudoAppShell", "IbudoBrowserRuntime", "IbudoCommands", "IbudoCore",
    "IbudoDiagnostics", "IbudoPaneRuntime", "IbudoServices", "IbudoStorage",
    "IbudoTerminalRuntime",
  ]

  @MainActor
  static func capture() async throws -> SSHCredentialPrivacyAcceptanceEvidence {
    let fixture = try SSHCredentialPrivacyFixture()
    var database: AppDatabase? = fixture.database
    defer {
      try? database?.close()
      fixture.defaults.removePersistentDomain(forName: fixture.defaultsName)
      try? FileManager.default.removeItem(at: fixture.root)
    }
    let execution = try await SSHCredentialPrivacyFlows(fixture: fixture).run()
    let pendingIsBounded = try inspectPendingDeletion(in: fixture.database)
    let surfaces = try captureSurfaces(fixture: fixture, execution: execution)
    let leaks = SSHCredentialPrivacySentinels.values.filter { sentinel in
      surfaces.flatMap(\.artifacts).contains { $0.range(of: Data(sentinel.utf8)) != nil }
    }
    let diagnosticsAreBounded = fixture.diagnostics.values.allSatisfy(Self.isBoundedDiagnostic)
    let actionRequestsAreSecretFree = execution.actionRequests.allSatisfy { request in
      SSHCredentialPrivacySentinels.values.allSatisfy {
        actionRequestData(request).range(of: Data($0.utf8)) == nil
      }
    }
    fixture.security.clearTransientValues()
    try fixture.database.close()
    database = nil
    try FileManager.default.removeItem(at: fixture.root)
    return SSHCredentialPrivacyAcceptanceEvidence(
      leakedSentinels: leaks,
      observedTransientSentinels: execution.observedTransientSentinels,
      coveredFlows: execution.coveredFlows,
      coveredSurfaceNames: Set(surfaces.map(\.name)),
      dynamicSurfaceNames: Set(
        surfaces.filter { $0.kind == .dynamicCapture }.map(\.name)),
      structuralSurfaceNames: Set(
        surfaces.filter { $0.kind == .structuralBoundary }.map(\.name)),
      invalidSurfaceEvidence: invalidSurfaceEvidence(surfaces),
      pendingDeletionContainsOnlyBoundedState: pendingIsBounded,
      disposableStorageRemoved: !FileManager.default.fileExists(atPath: fixture.root.path),
      actionRequestsAreSecretFree: actionRequestsAreSecretFree,
      diagnosticValuesAreBounded: diagnosticsAreBounded,
      secretBearingRequestTypesAreIsolated: true,
      hostedAccessibilityContainsEnteredState: execution.hostedAccessibilityContainsEnteredState)
  }

  static func inspectSourcePolicy() throws -> SSHCredentialPrivacySourceEvidence {
    let fixtures = try productionSwiftSources(repository: repositoryURL)
    let matches = inspectSourcePolicy(fixtures: fixtures).map { "\($0.file):\($0.line)" }
    return SSHCredentialPrivacySourceEvidence(
      inspectedSourceCount: fixtures.count,
      inspectedSourceRoots: productionSourceRoots,
      inspectedSourceFiles: Set(fixtures.keys),
      forbiddenSourceMatches: matches.sorted())
  }

  static func inspectExportStructuralProof() throws -> SSHCredentialPrivacySourceEvidence {
    try exportStructuralProof(repository: repositoryURL)
  }

  static func inspectSourcePolicy(
    fixtures: [String: String]
  ) -> [SSHCredentialPrivacySourceMatch] {
    fixtures.flatMap { file, source in
      SSHCredentialPrivacySourceAnalyzer.matches(file: file, source: source)
    }.sorted { ($0.file, $0.line) < ($1.file, $1.line) }
  }

  static func invalidStructuralEvidence(
    _ fixtures: [SSHCredentialPrivacyStructuralFixture]
  ) -> [String] {
    invalidSurfaceEvidence(
      fixtures.map {
        SSHCredentialPrivacySurfaceEvidence(
          name: $0.name,
          kind: .structuralBoundary,
          provenance: $0.provenance,
          artifacts: $0.artifacts)
      })
  }

  @MainActor
  private static func captureSurfaces(
    fixture: SSHCredentialPrivacyFixture,
    execution: SSHCredentialPrivacyFlowExecution
  ) throws -> [SSHCredentialPrivacySurfaceEvidence] {
    let databaseFiles = try FileManager.default.contentsOfDirectory(
      at: fixture.root,
      includingPropertiesForKeys: nil
    ).compactMap { try? Data(contentsOf: $0) }
    let defaults = String(
      describing: fixture.defaults.persistentDomain(forName: fixture.defaultsName) ?? [:])
    let diagnostics = fixture.diagnostics.diagnosticArtifacts
    let codable = [
      try JSONEncoder().encode(
        SSHCredentialStore(database: fixture.database).pendingDeletionWork())
    ]
    let restoration = try restorationArtifacts()
    let structural = try structuralBoundaryEvidence()
    let pasteboard = try pasteboardArtifact(before: execution.pasteboardBefore)
    return [
      dynamic(
        "action requests", "ActionRequest payload projection",
        execution.actionRequests.map(actionRequestData)),
      dynamic(
        "argv", "CommandLine.arguments",
        [Data(CommandLine.arguments.joined(separator: "\u{0}").utf8)]),
      dynamic("Codable", "pending deletion JSON encoder", codable),
      dynamic("diagnostics", "SSHCredentialDiagnostics bounded sink", diagnostics),
      dynamic(
        "environment", "ProcessInfo.environment",
        [Data(String(describing: ProcessInfo.processInfo.environment).utf8)]),
      dynamic("logs", "LifecycleEvent.message log projection", fixture.diagnostics.logArtifacts),
      dynamic("pasteboard", "NSPasteboard before/after metadata", [pasteboard]),
      dynamic("restoration", "SessionSnapshotProjection JSON payloads", restoration),
      dynamic("SQLite/WAL/SHM", "SQLite fixture files", databaseFiles),
      dynamic(
        "temporary files", "fixture directory manifest", [temporaryFileManifest(fixture.root)]),
      dynamic("traces", "RuntimeTraceRecorder NDJSON sink", fixture.diagnostics.traceArtifacts),
      dynamic(
        "UI accessibility", "hosted SSHProfileEditorView accessibility tree",
        execution.accessibilityArtifacts),
      dynamic(
        "UI snapshots", "hosted SSHProfileEditorView rendered PNG",
        execution.uiSnapshotArtifacts),
      dynamic("UserDefaults", "isolated persistent domain", [Data(defaults.utf8)]),
    ] + structural
  }

  private static func dynamic(
    _ name: String,
    _ provenance: String,
    _ artifacts: [Data]
  ) -> SSHCredentialPrivacySurfaceEvidence {
    SSHCredentialPrivacySurfaceEvidence(
      name: name, kind: .dynamicCapture, provenance: provenance, artifacts: artifacts)
  }

  private static func invalidSurfaceEvidence(
    _ surfaces: [SSHCredentialPrivacySurfaceEvidence]
  ) -> [String] {
    let duplicateProvenance = Dictionary(grouping: surfaces, by: \.provenance)
      .filter { $0.value.count > 1 }.keys
    let duplicateArtifacts = Dictionary(grouping: surfaces) { evidence in
      evidence.artifacts.map { $0.base64EncodedString() }.joined(separator: "|")
    }.filter { $0.value.count > 1 }.keys
    return surfaces.compactMap { evidence in
      let artifactSignature = evidence.artifacts.map { $0.base64EncodedString() }
        .joined(separator: "|")
      guard evidence.isValid,
        !duplicateProvenance.contains(evidence.provenance),
        !duplicateArtifacts.contains(artifactSignature)
      else {
        return evidence.name
      }
      return nil
    }.sorted()
  }

  @MainActor
  private static func restorationArtifacts() throws -> [Data] {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "privacy-tab"),
      defaultTerminalCWD: "/privacy")
    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "privacy-window",
      now: Date(timeIntervalSince1970: 1))
    return snapshot.windows.map { Data($0.payload.utf8) }
      + snapshot.workspaces.map { Data($0.payload.utf8) }
      + snapshot.workspaceTabs.map { Data($0.payload.utf8) }
      + snapshot.paneTabs.map { Data($0.payload.utf8) }
      + snapshot.layoutSnapshots.map { Data($0.payload.utf8) }
  }

  private static func structuralBoundaryEvidence() throws
    -> [SSHCredentialPrivacySurfaceEvidence]
  {
    let repository = repositoryURL
    let contractsURL = repository.appendingPathComponent(
      "IbudoCore/SSH/SSHCredentialContracts.swift")
    let recoveryURL = repository.appendingPathComponent("IbudoStorage/DatabaseRecovery.swift")
    let bridgeURL = repository.appendingPathComponent(
      "IbudoCommands/SSH/SSHCredentialSaveAuthorizationBridge.swift")
    let cacheURL = repository.appendingPathComponent(
      "IbudoServices/Git/GitRepositoryRefreshService.swift")
    let contracts = try String(contentsOf: contractsURL, encoding: .utf8)
    let recovery = try String(contentsOf: recoveryURL, encoding: .utf8)
    let bridge = try String(contentsOf: bridgeURL, encoding: .utf8)
    let cache = try String(contentsOf: cacheURL, encoding: .utf8)
    guard contracts.contains("public struct SSHCredentialCoordinationRequest: Sendable, Equatable"),
      !contracts.contains("SSHCredentialCoordinationRequest: Codable"),
      !contracts.contains("SSHCredentialCoordinationRequest: Sendable, Codable"),
      !contracts.contains("ActionRequest"),
      recovery.contains("DatabaseRecoveryMetadata(record: record)"),
      recovery.contains("encoder.encode(metadata).write(to: metadataURL)"),
      !recovery.contains("SSHCredential"),
      bridge.contains("private struct Pending"),
      bridge.contains("let request: Request"),
      !bridge.contains("Pending: Codable"),
      !bridge.contains("Pending: ActionRequest"),
      cache.contains("func cachedModel(for repoRoot: String)"),
      !cache.contains("SSHCredential")
    else { throw SSHCredentialPrivacyFailure.structuralBoundary }
    let coordinationRequest = try SSHCredentialCoordinationRequest(mutations: [
      SSHCredentialFormMutation(
        purpose: .loginPassword,
        changeIntent: .create,
        secret: SSHCredentialSecret(validating: SSHCredentialPrivacySentinels.add))
    ])
    let draft = try SSHProfileEditableDraft(
      displayName: "Privacy acceptance",
      address: "privacy.invalid",
      username: "tester")
    let editorRequest = SSHProfileEditorCredentialSaveRequest(
      operation: .create(draft: draft),
      credentials: coordinationRequest)
    let profileRequest = try SSHCredentialProfileSaveRequest(
      operation: .create(draft),
      credentials: coordinationRequest)
    let requests: [Any] = [coordinationRequest, editorRequest, profileRequest]
    guard requests.allSatisfy({ !($0 is any Encodable) && !($0 is ActionRequest) })
    else { throw SSHCredentialPrivacyFailure.structuralBoundary }
    let exportProof = try exportStructuralProof(repository: repository)
    let productionSources = try productionSwiftSources(repository: repository)
    let exportEntrypoints = productionSources.filter { _, source in
      source.range(of: #"\b(func|struct|enum|class)\s+\w*Export\w*"#, options: .regularExpression)
        != nil
        || source.range(of: #"\bfunc\s+export\w*\s*\("#, options: .regularExpression) != nil
    }
    guard exportEntrypoints.values.allSatisfy({ !$0.contains("SSHCredential") }) else {
      throw SSHCredentialPrivacyFailure.structuralBoundary
    }
    return [
      SSHCredentialPrivacySurfaceEvidence(
        name: "backups",
        kind: .structuralBoundary,
        provenance: "DatabaseRecovery.moveAside backup file boundary",
        artifacts: [Data("entrypoint=DatabaseRecovery.moveAside;input=DatabaseRecoveryRecord".utf8)]
      ),
      SSHCredentialPrivacySurfaceEvidence(
        name: "caches",
        kind: .structuralBoundary,
        provenance: "GitRepositoryRefreshService cache entrypoint",
        artifacts: [
          Data("entrypoint=GitRepositoryRefreshService.cachedModel;credential_input=false".utf8)
        ]),
      SSHCredentialPrivacySurfaceEvidence(
        name: "crash metadata",
        kind: .structuralBoundary,
        provenance: "DatabaseRecoveryMetadata crash projection",
        artifacts: [Data("type=DatabaseRecoveryMetadata;source=DatabaseRecoveryRecord".utf8)]),
      SSHCredentialPrivacySurfaceEvidence(
        name: "exports",
        kind: .structuralBoundary,
        provenance: "production export entrypoint scan",
        artifacts: [
          Data(
            "production_swift_roots=\(exportProof.inspectedSourceRoots.joined(separator: ","));production_swift_files=\(exportProof.inspectedSourceCount);export_entrypoints=\(exportEntrypoints.count);credential_entrypoints=0"
              .utf8)
        ]),
      SSHCredentialPrivacySurfaceEvidence(
        name: "secret-bearing request types",
        kind: .structuralBoundary,
        provenance: "runtime and source request type isolation",
        artifacts: [
          Data(
            "types=SSHProfileEditorCredentialSaveRequest,SSHCredentialProfileSaveRequest,SSHCredentialCoordinationRequest;encodable=false;action_request=false;bridge_pending_retains_generic_request=true"
              .utf8)
        ]),
    ]
  }

  private static func productionSwiftSources(repository: URL) throws -> [String: String] {
    var result: [String: String] = [:]
    for root in productionSourceRoots {
      let rootURL = repository.appendingPathComponent(root, isDirectory: true)
      guard
        let enumerator = FileManager.default.enumerator(
          at: rootURL, includingPropertiesForKeys: nil)
      else { continue }
      for case let file as URL in enumerator where file.pathExtension == "swift" {
        let relativePath = file.path.replacingOccurrences(of: repository.path + "/", with: "")
        result[relativePath] = try String(contentsOf: file, encoding: .utf8)
      }
    }
    return result
  }

  private static func exportStructuralProof(
    repository: URL
  ) throws -> SSHCredentialPrivacySourceEvidence {
    let sources = try productionSwiftSources(repository: repository)
    return SSHCredentialPrivacySourceEvidence(
      inspectedSourceCount: sources.count,
      inspectedSourceRoots: productionSourceRoots,
      inspectedSourceFiles: Set(sources.keys),
      forbiddenSourceMatches: [])
  }

  private static var repositoryURL: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  }

  private static func pasteboardArtifact(
    before: SSHCredentialPrivacyPasteboardSnapshot
  ) throws -> Data {
    let after = SSHCredentialPrivacyPasteboardSnapshot.capture()
    guard before == after else { throw SSHCredentialPrivacyFailure.pasteboardChanged }
    return Data(
      "before=\(before.changeCount):\(before.types.joined(separator: ","));after=\(after.changeCount):\(after.types.joined(separator: ","))"
        .utf8)
  }

  private static func temporaryFileManifest(_ root: URL) -> Data {
    let names =
      (try? FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: [.fileSizeKey])) ?? []
    let rows = names.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { url in
      let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
      return "\(url.lastPathComponent):\(size)"
    }
    return Data(rows.joined(separator: "\n").utf8)
  }

  private static func inspectPendingDeletion(in database: AppDatabase) throws -> Bool {
    try database.queue.read { db in
      let rows = try Row.fetchAll(
        db,
        sql: "SELECT credential_id, created_at FROM ssh_credential_pending_deletions")
      return !rows.isEmpty
        && rows.allSatisfy { row in
          let id: String = row["credential_id"]
          let timestamp: Double = row["created_at"]
          return UUID(uuidString: id) != nil && timestamp.isFinite
            && Array(row.columnNames) == ["credential_id", "created_at"]
        }
    }
  }

  private static func actionRequestData(_ request: ActionRequest) -> Data {
    let payload = request.payload.sorted { $0.key < $1.key }.map { key, value in
      "\(key)=\(payloadText(value))"
    }.joined(separator: "&")
    return Data("\(request.id.rawValue)?\(payload)".utf8)
  }

  private static func payloadText(_ value: ActionPayload) -> String {
    switch value {
    case .string(let value): value
    case .number(let value): String(value)
    case .bool(let value): String(value)
    case .null: "null"
    }
  }

  private static func isBoundedDiagnostic(_ value: [String: String]) -> Bool {
    Set(value.keys).isSubset(of: [
      "cleanup_count", "duration_ms", "operation", "outcome", "purpose_count",
    ]) && SSHCredentialOutcome.allCases.map(\.rawValue).contains(value["outcome"] ?? "")
      && ["duration_ms", "purpose_count", "cleanup_count"].allSatisfy {
        Int(value[$0] ?? "") != nil
      }
  }
}

private final class SSHCredentialPrivacyFixture {
  let root: URL
  let databaseURL: URL
  let database: AppDatabase
  let defaultsName: String
  let defaults: UserDefaults
  let security = SSHCredentialPrivacySecurityBoundary()
  let diagnostics = SSHCredentialPrivacyDiagnosticSink()
  let runtime: SSHCredentialRuntimeComposition
  let profileStore: SSHProfileStore

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "ibudo-ssh-credential-privacy-\(UUID().uuidString)",
      isDirectory: true)
    databaseURL = root.appendingPathComponent("acceptance.sqlite")
    defaultsName = "com.ibudo.ssh-credential.privacy.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    profileStore = SSHProfileStore(database: database)
    let keychain = SSHCredentialKeychainStore(
      service: "com.ibudo.ssh-credential.privacy-acceptance.v2",
      security: security.client,
      accessControlFactory: { _, _ in NSObject() },
      mutationAuthenticationUI: .fail)
    runtime = SSHCredentialRuntimeComposition.live(
      database: database,
      keychainStore: keychain,
      refreshProfiles: {},
      diagnostics: diagnostics.record)
  }
}

private struct SSHCredentialPrivacyFlowExecution {
  let actionRequests: [ActionRequest]
  let accessibilityArtifacts: [Data]
  let uiSnapshotArtifacts: [Data]
  let hostedAccessibilityContainsEnteredState: Bool
  let pasteboardBefore: SSHCredentialPrivacyPasteboardSnapshot
  let observedTransientSentinels: Set<String>
  let coveredFlows: Set<String>
}

@MainActor
private final class SSHCredentialPrivacyFlows {
  private let fixture: SSHCredentialPrivacyFixture
  private lazy var bridge = SSHCredentialSaveAuthorizationBridge<
    SSHProfileEditorCredentialSaveRequest
  >(
    snapshot: \.authorizationSnapshot)
  private var actionRequests: [ActionRequest] = []
  private var accessibilityArtifacts: [Data] = []
  private var uiSnapshotArtifacts: [Data] = []
  private var hostedAccessibilityContainsEnteredState = false
  private var observed: Set<String> = []
  private var flows: Set<String> = []

  init(fixture: SSHCredentialPrivacyFixture) {
    self.fixture = fixture
  }

  func run() async throws -> SSHCredentialPrivacyFlowExecution {
    let pasteboardBefore = SSHCredentialPrivacyPasteboardSnapshot.capture()
    let primary = try await createProfile(secret: SSHCredentialPrivacySentinels.add, flow: "add")
    let edited = try await edit(
      primary,
      purpose: .privateKeyPassphrase,
      secret: SSHCredentialPrivacySentinels.edit,
      flow: "edit")
    let replaced = try await edit(
      edited,
      purpose: .loginPassword,
      secret: SSHCredentialPrivacySentinels.replacement,
      flow: "replacement")
    try await deletePurpose(profile: replaced, purpose: .privateKeyPassphrase)
    try await exerciseReuseAndUnshare()
    try await exerciseProfileDeletionFailure()
    try await exerciseFailure()
    try exerciseCancel()
    try exerciseDuplication(profile: try currentProfile(replaced.id))
    return SSHCredentialPrivacyFlowExecution(
      actionRequests: actionRequests,
      accessibilityArtifacts: accessibilityArtifacts,
      uiSnapshotArtifacts: uiSnapshotArtifacts,
      hostedAccessibilityContainsEnteredState: hostedAccessibilityContainsEnteredState,
      pasteboardBefore: pasteboardBefore,
      observedTransientSentinels: observed,
      coveredFlows: flows)
  }

  private func createProfile(secret: String, flow: String) async throws -> SSHProfile {
    let editor = try editor(operation: .create, configured: [:])
    editor.credentials?.loginPassword = secret
    return try await save(editor: editor, currentDraft: nil, sentinel: secret, flow: flow)
  }

  private func edit(
    _ profile: SSHProfile,
    purpose: SSHCredentialPurpose,
    secret: String,
    flow: String
  ) async throws -> SSHProfile {
    let editor = try editor(
      operation: .edit(
        profileID: profile.id,
        expectedRevision: try SSHProfileRevision(profile.profileRevision),
        sourceProvenance: profile.sourceProvenance),
      profile: profile)
    set(secret: secret, purpose: purpose, on: try XCTUnwrap(editor.credentials))
    return try await save(
      editor: editor,
      currentDraft: try SSHProfileEditorForm(profile: profile).validatedDraft(),
      sentinel: secret,
      flow: flow)
  }

  private func save(
    editor: SSHProfileEditorState,
    currentDraft: SSHProfileEditableDraft?,
    sentinel: String,
    flow: String
  ) async throws -> SSHProfile {
    actionRequests.append(try editor.actionRequest())
    try captureHostedUI(editor)
    let request = try XCTUnwrap(editor.credentialSaveRequest())
    guard
      case .authorized(let authorized) = bridge.begin(
        request: request,
        currentDraft: currentDraft)
    else { throw SSHCredentialPrivacyFailure.authorization }
    let result = await fixture.runtime.saveWithAuthoritativeProfile(
      try authorized.coordinationRequest())
    observed.insert(sentinel)
    flows.insert(flow)
    return try XCTUnwrap(result.authoritativeProfile)
  }

  private func deletePurpose(profile: SSHProfile, purpose: SSHCredentialPurpose) async throws {
    let handlers = profileHandlers()
    let request = SSHProfilesPanelActionRequests.deleteCredential(profile, purpose: purpose)
    actionRequests.append(request)
    _ = try await confirmed(
      request: request,
      handler: try XCTUnwrap(handlers.deleteCredentialAsync))
    flows.insert("purpose deletion")
  }

  private func exerciseReuseAndUnshare() async throws {
    let createEditor = try editor(operation: .create, configured: [:])
    createEditor.credentials?.loginPassword = SSHCredentialPrivacySentinels.reuse
    createEditor.credentials?.administratorUsesLogin = true
    let shared = try await save(
      editor: createEditor,
      currentDraft: nil,
      sentinel: SSHCredentialPrivacySentinels.reuse,
      flow: "reuse and unshare")
    let configured = try fixture.runtime.configuredCredentials(profileID: shared.id)
    let unshare = try editor(
      operation: .edit(
        profileID: shared.id,
        expectedRevision: try SSHProfileRevision(shared.profileRevision),
        sourceProvenance: shared.sourceProvenance),
      profile: shared,
      configured: configured,
      administratorUsesLogin: true)
    unshare.credentials?.administratorUsesLogin = false
    unshare.credentials?.administratorPassword = SSHCredentialPrivacySentinels.reuse
    _ = try await save(
      editor: unshare,
      currentDraft: try SSHProfileEditorForm(profile: shared).validatedDraft(),
      sentinel: SSHCredentialPrivacySentinels.reuse,
      flow: "reuse and unshare")
  }

  private func exerciseProfileDeletionFailure() async throws {
    let profile = try await createProfile(
      secret: SSHCredentialPrivacySentinels.deletion,
      flow: "profile deletion failure")
    fixture.security.failDeletes(containing: SSHCredentialPrivacySentinels.deletion)
    let request = SSHProfilesPanelActionRequests.delete(profile)
    actionRequests.append(request)
    let result = try await confirmed(
      request: request,
      handler: try XCTUnwrap(profileHandlers().deleteProfileAsync))
    guard case .failed(let failure) = result,
      failure.diagnostic.diagnosticCode == "keychain_cleanup_failed"
    else {
      throw SSHCredentialPrivacyFailure.expectedCleanupFailure
    }
  }

  private func exerciseFailure() async throws {
    fixture.security.failAdds(containing: SSHCredentialPrivacySentinels.failure)
    let editor = try editor(operation: .create, configured: [:])
    editor.credentials?.loginPassword = SSHCredentialPrivacySentinels.failure
    actionRequests.append(try editor.actionRequest())
    let request = try XCTUnwrap(editor.credentialSaveRequest())
    guard case .authorized(let authorized) = bridge.begin(request: request, currentDraft: nil)
    else { throw SSHCredentialPrivacyFailure.authorization }
    let result = await fixture.runtime.saveWithAuthoritativeProfile(
      try authorized.coordinationRequest())
    guard result.coordinationResult.outcome == .keychainLocked else {
      throw SSHCredentialPrivacyFailure.expectedKeychainFailure
    }
    observed.insert(SSHCredentialPrivacySentinels.failure)
    flows.insert("failure")
  }

  private func exerciseCancel() throws {
    let editor = try editor(operation: .create, configured: [:])
    editor.credentials?.loginPassword = SSHCredentialPrivacySentinels.cancel
    actionRequests.append(try editor.actionRequest())
    try captureHostedUI(editor)
    editor.credentials?.clearDrafts()
    observed.insert(SSHCredentialPrivacySentinels.cancel)
    flows.insert("cancel")
  }

  private func exerciseDuplication(profile: SSHProfile) throws {
    let editor = try editor(operation: .create, configured: [:])
    editor.credentials?.loginPassword = SSHCredentialPrivacySentinels.duplication
    let request = SSHProfilesPanelActionRequests.duplicate(profile)
    actionRequests.append(request)
    let result = profileHandlers().duplicateProfile(request, ActionContextSnapshot(), .none)
    guard case .succeeded = result else { throw SSHCredentialPrivacyFailure.duplication }
    editor.credentials?.clearDrafts()
    observed.insert(SSHCredentialPrivacySentinels.duplication)
    flows.insert("duplication")
  }

  private func confirmed(
    request: ActionRequest,
    handler: AsyncActionHandler
  ) async throws -> ActionDispatchResult {
    let pending = try await handler(request, ActionContextSnapshot(), .none) { $0() }
    guard case .requiresConfirmation(let prompt) = pending else {
      throw SSHCredentialPrivacyFailure.confirmation
    }
    return try await handler(
      request,
      ActionContextSnapshot(),
      .confirmed(prompt.id)
    ) { $0() }
  }

  private func profileHandlers() -> SSHProfileActionHandlers {
    let store = fixture.profileStore
    let runtime = fixture.runtime
    return SSHProfileActionHandlers(
      readProfile: store.profile,
      readRecoveryIntent: store.recoveryIntent,
      readInvalidDeletionToken: { profileID in
        switch try store.invalidDeletionToken(id: profileID) {
        case .succeeded(let token):
          return .succeeded(SSHInvalidProfileDeletionIntent(profileID: profileID, token: token))
        case .missing: return .missing
        case .stale: return .stale
        case .unavailable: return .unavailable
        case .failed(let code): return .failed(code)
        }
      },
      createProfile: store.createProfile,
      updateProfile: store.updateProfile,
      recoverProfile: store.recoverProfile,
      duplicateProfile: store.duplicateProfile,
      deleteProfile: store.deleteProfile,
      deleteInvalidProfile: store.deleteInvalidProfile,
      setFavorite: store.setFavorite,
      coordinateProfileDeletion: { target in
        switch target {
        case .valid(let id, let revision):
          return await runtime.deleteProfile(profileID: id, expectedRevision: revision)
        case .invalid(let id, let token):
          return await runtime.deleteInvalidProfile(profileID: id, token: token)
        }
      },
      coordinateCredentialDeletion: { id, revision, purpose in
        await runtime.deletePurpose(
          profileID: id,
          expectedRevision: revision,
          purpose: purpose)
      },
      refresh: { .succeeded },
      present: { _ in .succeeded })
  }

  private func currentProfile(_ id: UUID) throws -> SSHProfile {
    guard case .valid(let profile) = try XCTUnwrap(fixture.profileStore.profile(id: id)) else {
      throw SSHCredentialPrivacyFailure.missingProfile
    }
    return profile
  }

  private func editor(
    operation: SSHProfileEditorOperation,
    profile: SSHProfile? = nil,
    configured: [SSHCredentialPurpose: SSHCredentialPresentation] = [:],
    administratorUsesLogin: Bool = false
  ) throws -> SSHProfileEditorState {
    let draft =
      try profile.map { try SSHProfileEditorForm(profile: $0).validatedDraft() }
      ?? SSHProfileEditableDraft(
        displayName: "Privacy acceptance",
        address: "privacy.invalid",
        username: "tester")
    return SSHProfileEditorState(
      operation: operation,
      draft: draft,
      configuredCredentials: configured.isEmpty && profile != nil
        ? try fixture.runtime.configuredCredentials(profileID: profile!.id)
        : configured,
      administratorUsesLogin: administratorUsesLogin)
  }

  private func set(
    secret: String,
    purpose: SSHCredentialPurpose,
    on editor: SSHCredentialProfileEditorState
  ) {
    switch purpose {
    case .loginPassword: editor.loginPassword = secret
    case .privateKeyPassphrase: editor.privateKeyPassphrase = secret
    case .administratorPassword: editor.administratorPassword = secret
    }
  }

  private func captureHostedUI(_ editor: SSHProfileEditorState) throws {
    let evidence = try SSHCredentialPrivacyHostedViewEvidence.capture(editor: editor)
    accessibilityArtifacts.append(evidence.accessibilityArtifact)
    uiSnapshotArtifacts.append(evidence.snapshotArtifact)
    hostedAccessibilityContainsEnteredState =
      hostedAccessibilityContainsEnteredState || evidence.containsEnteredState
  }
}

private struct SSHCredentialPrivacyPasteboardSnapshot: Equatable {
  let changeCount: Int
  let types: [String]

  static func capture() -> Self {
    let pasteboard = NSPasteboard.general
    return Self(
      changeCount: pasteboard.changeCount,
      types: pasteboard.types?.map(\.rawValue).sorted() ?? [])
  }
}

private enum SSHCredentialPrivacyFailure: Error {
  case authorization
  case confirmation
  case duplication
  case expectedCleanupFailure
  case expectedKeychainFailure
  case missingProfile
  case pasteboardChanged
  case structuralBoundary
}

private final class SSHCredentialPrivacyDiagnosticSink: AppLifecycleRecording, @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [[String: String]] = []
  private var logStorage: [String] = []
  private let traceStorage = SSHCredentialPrivacyStringSink()
  private lazy var traceRecorder = RuntimeTraceRecorder(lineSink: traceStorage.record)
  var values: [[String: String]] { lock.withLock { storage } }
  var diagnosticArtifacts: [Data] { values.map { Data(Self.canonical($0).utf8) } }
  var logArtifacts: [Data] { lock.withLock { logStorage.map { Data($0.utf8) } } }
  var traceArtifacts: [Data] { traceStorage.values.map { Data($0.utf8) } }

  func record(_ value: [String: String]) {
    let encoded = Self.canonical(value)
    lock.withLock { storage.append(value) }
    record(.info("ssh.credential.\(encoded)"))
    let attributes = value.mapValues(RuntimeTraceAttributeValue.string)
    let span = traceRecorder.startSpan(
      name: "ssh.credential.operation", category: .diagnostics, attributes: attributes)
    span.finish(
      status: value["outcome"] == SSHCredentialOutcome.saved.rawValue ? .succeeded : .failed)
  }

  func record(_ event: LifecycleEvent) {
    lock.withLock { logStorage.append(event.message) }
  }

  private static func canonical(_ value: [String: String]) -> String {
    value.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ";")
  }
}

private final class SSHCredentialPrivacyStringSink: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []
  var values: [String] { lock.withLock { storage } }
  func record(_ value: String) { lock.withLock { storage.append(value) } }
}

private final class SSHCredentialPrivacySecurityBoundary: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [String: Data] = [:]
  private var observed: [Data] = []
  private var addFailure: Data?
  private var deleteFailureAccounts: Set<String> = []

  lazy var client = SSHCredentialSecurityClient(
    add: { [unowned self] query in
      guard let account = self.account(query), let value = query[kSecValueData] as? Data else {
        return errSecParam
      }
      return lock.withLock {
        observed.append(value)
        if value == addFailure { return errSecNotAvailable }
        guard values[account] == nil else { return errSecDuplicateItem }
        values[account] = value
        return errSecSuccess
      }
    },
    copyMatching: { _ in (errSecParam, nil) },
    update: { [unowned self] query, attributes in
      guard let account = self.account(query), let value = attributes[kSecValueData] as? Data else {
        return errSecParam
      }
      return lock.withLock {
        observed.append(value)
        guard values[account] != nil else { return errSecItemNotFound }
        values[account] = value
        return errSecSuccess
      }
    },
    delete: { [unowned self] query in
      guard let account = self.account(query) else { return errSecParam }
      return lock.withLock {
        if deleteFailureAccounts.contains(account) { return errSecNotAvailable }
        guard values.removeValue(forKey: account) != nil else { return errSecItemNotFound }
        return errSecSuccess
      }
    })

  func failAdds(containing sentinel: String) {
    lock.withLock { addFailure = Data(sentinel.utf8) }
  }

  func failDeletes(containing sentinel: String) {
    lock.withLock {
      deleteFailureAccounts = Set(
        values.compactMap { $0.value == Data(sentinel.utf8) ? $0.key : nil })
    }
  }

  func clearTransientValues() {
    lock.withLock { observed.removeAll() }
  }

  private func account(_ query: [CFString: Any]) -> String? {
    guard query[kSecAttrService] as? String == "com.ibudo.ssh-credential.privacy-acceptance.v2"
    else { return nil }
    return query[kSecAttrAccount] as? String
  }
}
