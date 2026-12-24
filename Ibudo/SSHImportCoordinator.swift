import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices

typealias SSHImportPreviewLoader = @Sendable () async -> SSHImportPreview
typealias SSHImportAliasConfirmation =
  @Sendable ([String]) async -> SSHImportConfirmationResult

protocol HeadlessSSHImportSession: Sendable {
  func load(validate: @Sendable (SSHImportPreview) throws -> Void) async throws -> SSHImportPreview
  func confirm(aliases: [String]) async throws -> Int
}

extension ServerSSHImportSession: HeadlessSSHImportSession {}

struct SSHImportDiagnostic: Equatable, Sendable {
  let operation: String
  let result: String
  let aliasCount: Int
  let newCount: Int
  let selectedCount: Int
  let durationBucket: String
  let boundedErrorCode: SSHImportBoundedErrorCode?
}

enum SSHImportBoundedErrorCode: String, CaseIterable, Equatable, Sendable {
  case unreadableRoot = "unreadable_root"
  case invalidRoot = "invalid_root"
  case resourceLimitExceeded = "resource_limit_exceeded"
  case previewUnavailable = "preview_unavailable"
  case confirmationFailed = "confirmation_failed"
}

@MainActor
final class SSHImportCoordinator {
  let state: SSHImportPreviewState

  private let loadPreview: SSHImportPreviewLoader
  private let confirmAliases: SSHImportAliasConfirmation
  private let recordDiagnostic: @MainActor @Sendable (SSHImportDiagnostic) -> Void
  private let refreshProfiles: @MainActor @Sendable () -> Void
  private var importTask: Task<Void, Never>?
  private var importStartedAt: ContinuousClock.Instant?
  private var headlessSession: (any HeadlessSSHImportSession)?
  private var headlessPreview: (token: String, aliases: [String])?
  private var headlessBusy = false
  private var serverSession: ServerSSHImportSession?
  private var pendingDiscard: Task<Void, Never>?
  private var unconfirmedImport: (preview: SSHImportPreview, aliases: [String])?

  init(
    state: SSHImportPreviewState,
    loadPreview: @escaping SSHImportPreviewLoader,
    confirmAliases: @escaping SSHImportAliasConfirmation,
    headlessSession: (any HeadlessSSHImportSession)? = nil,
    recordDiagnostic: @escaping @MainActor @Sendable (SSHImportDiagnostic) -> Void = { _ in },
    refreshProfiles: @escaping @MainActor @Sendable () -> Void = {}
  ) {
    self.state = state
    self.loadPreview = loadPreview
    self.confirmAliases = confirmAliases
    self.headlessSession = headlessSession
    self.recordDiagnostic = recordDiagnostic
    self.refreshProfiles = refreshProfiles
  }

  convenience init(
    state: SSHImportPreviewState,
    service: ServerSSHService,
    recordDiagnostic: @escaping @MainActor @Sendable (SSHImportDiagnostic) -> Void = { _ in },
    refreshProfiles: @escaping @MainActor @Sendable () -> Void = {}
  ) {
    let serverSession = ServerSSHImportSession(service: service)
    self.init(
      state: state,
      loadPreview: {
        do { return try await serverSession.load() } catch {
          return SSHImportPreview(rootFailure: .previewUnavailable)
        }
      },
      confirmAliases: { aliases in await Self.apply(session: serverSession, aliases: aliases) },
      recordDiagnostic: recordDiagnostic, refreshProfiles: refreshProfiles)
    self.serverSession = serverSession
    headlessSession = ServerSSHImportSession(service: service)
  }

  var previewAction: AsyncActionHandler {
    { [self] request, _, _, _ in
      guard let headlessSession, !headlessBusy else { return Self.importUnavailable() }
      headlessBusy = true
      defer { headlessBusy = false }
      let token = UUID().uuidString
      let preview: SSHImportPreview
      do {
        preview = try await headlessSession.load { preview in
          guard preview.rootFailure == nil else { throw HeadlessPreviewError.invalidSource }
          guard Self.previewResponseFits(preview, actionID: request.id, token: token) else {
            throw HeadlessPreviewError.tooLarge
          }
        }
      } catch HeadlessPreviewError.tooLarge {
        return .unavailable(ActionUnavailable(
          reason: "OpenSSH import preview exceeds the local control response limit.",
          diagnosticCode: "ssh_import_preview_too_large"))
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        return Self.importUnavailable()
      }
      headlessPreview = (token, preview.newAliases)
      return Self.previewResult(preview, actionID: request.id, token: token)
    }
  }

  private enum HeadlessPreviewError: Error {
    case invalidSource, tooLarge
  }

  private nonisolated static func previewResponseFits(
    _ preview: SSHImportPreview, actionID: ActionID, token: String
  ) -> Bool {
    // The endpoint bounds this request ID in bytes. NUL is the longest JSON escape per byte.
    let requestID = String(repeating: "\0", count: 128)
    return LocalControlResponse.localControlDispatchResponse(
      requestID: requestID, result: previewResult(preview, actionID: actionID, token: token)
    ).encoded().count <= LocalControlSocketServer.maxResponseBytes
  }

  private nonisolated static func previewResult(
    _ preview: SSHImportPreview, actionID: ActionID, token: String
  ) -> ActionDispatchResult {
    let candidates = preview.aliases.map(candidateBody)
    return .succeeded(ActionDispatchReceipt(
      actionID: actionID, details: ["preview_token": .string(token), "candidates": .array(candidates)]))
  }

  var applyAction: AsyncActionHandler {
    { [self] request, _, _, _ in
      guard let headlessSession, !headlessBusy, let preview = headlessPreview,
        case .string(preview.token)? = request.payload["preview_token"], !preview.aliases.isEmpty
      else { return Self.importUnavailable() }
      headlessBusy = true
      defer { headlessBusy = false }
      switch await Self.apply(session: headlessSession, aliases: preview.aliases) {
      case .succeeded(let count):
        headlessPreview = nil
        refreshProfiles()
        return .succeeded(ActionDispatchReceipt(
          actionID: request.id, details: ["imported_count": .number(Double(count))]))
      case .failure(.outcomeLost):
        headlessPreview = nil
        refreshProfiles()
        return Self.importUnavailable(
          "The import could not be confirmed. Check your SSH profiles before importing again.")
      case .failure(.unconfirmed):
        return Self.importUnavailable(
          "The import is unconfirmed. Run it again with the same preview token to check its original result.")
      case .failure:
        return Self.importUnavailable()
      case .cancelled:
        throw CancellationError()
      }
    }
  }

  private nonisolated static func candidateBody(_ alias: SSHImportAlias) -> LocalControlJSONValue {
    .object([
      "alias": .string(alias.alias), "source_file": .string(alias.sourceFile),
      "line": .number(Double(alias.line)), "already_imported": .bool(alias.alreadyImported),
      "selected": .bool(!alias.alreadyImported),
    ])
  }

  private static func importUnavailable(
    _ reason: String = "OpenSSH import could not be completed."
  ) -> ActionDispatchResult {
    .unavailable(ActionUnavailable(
      reason: reason, diagnosticCode: "ssh_import_unavailable"))
  }

  private static func apply(
    session: any HeadlessSSHImportSession, aliases: [String]
  ) async -> SSHImportConfirmationResult {
    do {
      return .succeeded(importedCount: try await session.confirm(aliases: aliases))
    } catch ServerServiceError.remote(let code, _) where code == "ssh_operation_unconfirmed" {
      return .failure(.unconfirmed)
    } catch ServerServiceError.remote(let code, _) where code == "ssh_operation_outcome_lost" {
      return .failure(.outcomeLost)
    } catch is CancellationError {
      return .cancelled
    } catch {
      return .failure(.confirmationFailed)
    }
  }

  func beginImport() -> ActionDispatchResult {
    guard importTask == nil else {
      return .succeeded(ActionDispatchReceipt(actionID: "ssh.import_openssh_config"))
    }
    if let unconfirmedImport {
      state.presentUnconfirmed(unconfirmedImport.preview, aliases: unconfirmedImport.aliases)
      return .succeeded(ActionDispatchReceipt(actionID: "ssh.import_openssh_config"))
    }
    importStartedAt = .now
    importTask = Task { [weak self, loadPreview, pendingDiscard] in
      await pendingDiscard?.value
      guard !Task.isCancelled else { return }
      let preview = await loadPreview()
      guard !Task.isCancelled, let self else { return }
      self.state.present(preview)
      self.recordDiagnostic(
        Self.previewDiagnostic(preview, duration: self.importStartedAt?.duration(to: .now)))
      self.importTask = nil
      self.importStartedAt = nil
    }
    return .succeeded(ActionDispatchReceipt(actionID: "ssh.import_openssh_config"))
  }

  func cancel() {
    importTask?.cancel()
    importTask = nil
    recordDiagnostic(Self.diagnostic(operation: "preview", result: "cancelled"))
    importStartedAt = nil
    state.dismiss()
    if let serverSession {
      pendingDiscard = Task { await serverSession.cancel() }
    }
  }

  func confirm(_ aliases: [String]) async -> SSHImportConfirmationResult {
    let startedAt = ContinuousClock.now
    let preview = state.preview
    let result = await confirmAliases(aliases)
    let resultCode: String
    let errorCode: SSHImportBoundedErrorCode?
    switch result {
    case .succeeded:
      unconfirmedImport = nil
      (resultCode, errorCode) = ("succeeded", nil)
      refreshProfiles()
    case .cancelled: (resultCode, errorCode) = ("cancelled", nil)
    case .failure(let code):
      if code == .unconfirmed, unconfirmedImport == nil, let preview {
        unconfirmedImport = (preview, aliases)
      } else if code == .outcomeLost {
        // The server no longer has the import's result, so offering it again can
        // never settle. The profile list shows what it did.
        unconfirmedImport = nil
        refreshProfiles()
      }
      (resultCode, errorCode) = ("failed", .confirmationFailed)
    }
    recordDiagnostic(
      Self.diagnostic(
        operation: "confirm",
        result: resultCode,
        selectedCount: aliases.count,
        duration: startedAt.duration(to: .now),
        boundedErrorCode: errorCode))
    return result
  }

  func waitForImportForTesting() async {
    await importTask?.value
  }

  private static func previewDiagnostic(
    _ preview: SSHImportPreview,
    duration: Duration?
  ) -> SSHImportDiagnostic {
    diagnostic(
      operation: "preview",
      result: preview.rootFailure == nil ? "succeeded" : "failed",
      aliasCount: preview.aliases.count,
      newCount: preview.newAliases.count,
      selectedCount: preview.newAliases.count,
      duration: duration,
      boundedErrorCode: preview.rootFailure.map {
        switch $0 {
        case .unreadableRoot: .unreadableRoot
        case .invalidRoot: .invalidRoot
        case .resourceLimitExceeded: .resourceLimitExceeded
        case .previewUnavailable: .previewUnavailable
        }
      })
  }

  private static func diagnostic(
    operation: String,
    result: String,
    aliasCount: Int = 0,
    newCount: Int = 0,
    selectedCount: Int = 0,
    duration: Duration? = nil,
    boundedErrorCode: SSHImportBoundedErrorCode? = nil
  ) -> SSHImportDiagnostic {
    SSHImportDiagnostic(
      operation: operation,
      result: result,
      aliasCount: min(aliasCount, SSHImportLimits.maxAliases),
      newCount: min(newCount, SSHImportLimits.maxAliases),
      selectedCount: min(selectedCount, SSHImportLimits.maxAliases),
      durationBucket: durationBucket(duration),
      boundedErrorCode: boundedErrorCode
    )
  }

  private static func durationBucket(_ duration: Duration?) -> String {
    guard let duration else { return "not_started" }
    if duration < .milliseconds(100) { return "under_100ms" }
    if duration < .seconds(1) { return "under_1s" }
    if duration < .seconds(10) { return "under_10s" }
    return "10s_or_more"
  }
}
