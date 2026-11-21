import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices

typealias SSHImportConfigChooser = @MainActor @Sendable () -> URL?
typealias SSHImportPreviewLoader = @Sendable (URL) async -> SSHImportPreview
typealias SSHImportProfileConfirmation =
  @Sendable ([SSHProfile]) async -> SSHImportConfirmationResult

protocol HeadlessSSHImportSession: Sendable {
  func load(
    ownerPath: String?, validate: @Sendable (SSHImportPreview) throws -> Void
  ) async throws -> SSHImportPreview
  func confirm(profiles: [SSHProfile], selection: SSHImportSelection) async throws -> Int
}

extension ServerSSHImportSession: HeadlessSSHImportSession {}

struct SSHImportDiagnostic: Equatable, Sendable {
  let operation: String
  let result: String
  let acceptedCount: Int
  let warnedCount: Int
  let rejectedCount: Int
  let selectedCount: Int
  let sourceFileCount: Int
  let durationBucket: String
  let boundedErrorCode: SSHImportBoundedErrorCode?
}

enum SSHImportBoundedErrorCode: String, CaseIterable, Equatable, Sendable {
  case unreadableRoot = "unreadable_root"
  case invalidRoot = "invalid_root"
  case resourceLimitExceeded = "resource_limit_exceeded"
  case confirmationFailed = "confirmation_failed"
}

@MainActor
final class SSHImportCoordinator {
  let state: SSHImportPreviewState

  private let chooseConfig: SSHImportConfigChooser
  private let loadPreview: SSHImportPreviewLoader
  private let confirmProfiles: SSHImportProfileConfirmation
  private let recordDiagnostic: @MainActor @Sendable (SSHImportDiagnostic) -> Void
  private let refreshProfiles: @MainActor @Sendable () -> Void
  private var importTask: Task<Void, Never>?
  private var importStartedAt: ContinuousClock.Instant?
  private var headlessSession: (any HeadlessSSHImportSession)?
  private var headlessPreview: (token: String, profiles: [SSHProfile])?
  private var headlessBusy = false
  private var serverSession: ServerSSHImportSession?
  private var pendingDiscard: Task<Void, Never>?
  private var unconfirmedImport: (preview: SSHImportPreview, selection: SSHImportSelection)?

  init(
    state: SSHImportPreviewState,
    chooseConfig: @escaping SSHImportConfigChooser,
    loadPreview: @escaping SSHImportPreviewLoader,
    confirmProfiles: @escaping SSHImportProfileConfirmation,
    headlessSession: (any HeadlessSSHImportSession)? = nil,
    recordDiagnostic: @escaping @MainActor @Sendable (SSHImportDiagnostic) -> Void = { _ in },
    refreshProfiles: @escaping @MainActor @Sendable () -> Void = {}
  ) {
    self.state = state
    self.chooseConfig = chooseConfig
    self.loadPreview = loadPreview
    self.confirmProfiles = confirmProfiles
    self.headlessSession = headlessSession
    self.recordDiagnostic = recordDiagnostic
    self.refreshProfiles = refreshProfiles
  }

  convenience init(
    state: SSHImportPreviewState,
    chooseConfig: @escaping SSHImportConfigChooser,
    service: ServerSSHService,
    recordDiagnostic: @escaping @MainActor @Sendable (SSHImportDiagnostic) -> Void = { _ in },
    refreshProfiles: @escaping @MainActor @Sendable () -> Void = {}
  ) {
    let serverSession = ServerSSHImportSession(service: service)
    self.init(
      state: state, chooseConfig: chooseConfig,
      loadPreview: { url in
        do { return try await serverSession.load(ownerPath: url.path) } catch {
          return try! SSHImportPreview(rootFailure: .unreadableRoot)
        }
      },
      confirmProfiles: { profiles in
        let selection = await MainActor.run {
          try? SSHImportSelection(
            acceptedProfileIDs: state.acceptedProfileIDs,
            warnedProfileIDs: state.warnedProfileIDs,
            acknowledgedExecutableRiskProfileIDs:
              state.acknowledgedExecutableRiskProfileIDs.intersection(state.warnedProfileIDs))
        }
        guard let selection else { return .failure(.confirmationFailed) }
        return await Self.apply(session: serverSession, profiles: profiles, selection: selection)
      },
      recordDiagnostic: recordDiagnostic, refreshProfiles: refreshProfiles)
    self.serverSession = serverSession
    headlessSession = ServerSSHImportSession(service: service)
  }

  var previewAction: AsyncActionHandler {
    { [self] request, _, _, _ in
      guard let headlessSession, !headlessBusy else { return Self.importUnavailable() }
      let path: String?
      if case .string(let supplied)? = request.payload["path"] {
        guard supplied.hasPrefix("/") else { return Self.importUnavailable() }
        path = supplied
      } else {
        path = nil
      }
      headlessBusy = true
      defer { headlessBusy = false }
      let token = UUID().uuidString
      let preview: SSHImportPreview
      do {
        preview = try await headlessSession.load(ownerPath: path) { preview in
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
      headlessPreview = (token, preview.confirmationProfiles(selection: .defaults))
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
    let candidates: [LocalControlJSONValue] = preview.outcomes.compactMap { outcome in
      switch outcome {
      case .accepted(let candidate):
        candidateBody(candidate.profile, selected: candidate.selectedByDefault)
      case .warned(let candidate):
        candidateBody(candidate.profile, selected: false)
      case .rejected:
        nil
      }
    }
    return .succeeded(ActionDispatchReceipt(
      actionID: actionID, details: ["preview_token": .string(token), "candidates": .array(candidates)]))
  }

  var applyAction: AsyncActionHandler {
    { [self] request, _, _, _ in
      guard let headlessSession, !headlessBusy, let preview = headlessPreview,
        case .string(preview.token)? = request.payload["preview_token"], !preview.profiles.isEmpty
      else { return Self.importUnavailable() }
      headlessBusy = true
      defer { headlessBusy = false }
      switch await Self.apply(session: headlessSession, profiles: preview.profiles, selection: .defaults) {
      case .succeeded(let count):
        headlessPreview = nil
        refreshProfiles()
        return .succeeded(ActionDispatchReceipt(
          actionID: request.id, details: ["imported_count": .number(Double(count))]))
      case .failure(.outcomeLost):
        headlessPreview = nil
        refreshProfiles()
        return Self.importUnavailable()
      case .failure:
        return Self.importUnavailable()
      case .cancelled:
        throw CancellationError()
      }
    }
  }

  private nonisolated static func candidateBody(_ profile: SSHProfile, selected: Bool) -> LocalControlJSONValue {
    .object([
      "display_name": .string(profile.displayName), "address": .string(profile.address),
      "selected": .bool(selected),
    ])
  }

  private static func importUnavailable() -> ActionDispatchResult {
    .unavailable(ActionUnavailable(
      reason: "OpenSSH import could not be completed.", diagnosticCode: "ssh_import_unavailable"))
  }

  private static func apply(
    session: any HeadlessSSHImportSession, profiles: [SSHProfile], selection: SSHImportSelection
  ) async -> SSHImportConfirmationResult {
    do {
      return .succeeded(importedCount: try await session.confirm(profiles: profiles, selection: selection))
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
      state.presentUnconfirmed(unconfirmedImport.preview, selection: unconfirmedImport.selection)
      return .succeeded(ActionDispatchReceipt(actionID: "ssh.import_openssh_config"))
    }
    guard let selectedURL = chooseConfig() else {
      recordDiagnostic(Self.diagnostic(operation: "preview", result: "cancelled"))
      return .succeeded(ActionDispatchReceipt(actionID: "ssh.import_openssh_config"))
    }
    importStartedAt = .now
    importTask = Task { [weak self, loadPreview, pendingDiscard] in
      await pendingDiscard?.value
      guard !Task.isCancelled else { return }
      let preview = await loadPreview(selectedURL)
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

  func confirm(_ profiles: [SSHProfile]) async -> SSHImportConfirmationResult {
    let startedAt = ContinuousClock.now
    let preview = state.preview
    let selection = try? SSHImportSelection(
      acceptedProfileIDs: state.acceptedProfileIDs,
      warnedProfileIDs: state.warnedProfileIDs,
      acknowledgedExecutableRiskProfileIDs:
        state.acknowledgedExecutableRiskProfileIDs.intersection(state.warnedProfileIDs))
    let result = await confirmProfiles(profiles)
    let resultCode: String
    let errorCode: SSHImportBoundedErrorCode?
    switch result {
    case .succeeded:
      unconfirmedImport = nil
      (resultCode, errorCode) = ("succeeded", nil)
      refreshProfiles()
    case .cancelled: (resultCode, errorCode) = ("cancelled", nil)
    case .failure(let code):
      if code == .unconfirmed, unconfirmedImport == nil, let preview, let selection {
        unconfirmedImport = (preview, selection)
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
        selectedCount: profiles.count,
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
    let accepted = preview.outcomes.compactMap { outcome -> SSHProfile? in
      guard case .accepted(let candidate) = outcome else { return nil }
      return candidate.profile
    }
    let warned = preview.outcomes.compactMap { outcome -> SSHProfile? in
      guard case .warned(let candidate) = outcome else { return nil }
      return candidate.profile
    }
    let rejectedCount = preview.outcomes.reduce(into: 0) { count, outcome in
      if case .rejected = outcome { count += 1 }
    }
    let sourceIDs = Set(
      preview.outcomes.flatMap { outcome -> [String] in
        switch outcome {
        case .accepted(let candidate):
          return candidate.profile.sourceProvenance.map { [$0.sourceID] } ?? []
        case .warned(let candidate):
          return candidate.profile.sourceProvenance.map { [$0.sourceID] } ?? []
        case .rejected(let rejection): return [rejection.location.sourceID]
        }
      })
    return diagnostic(
      operation: "preview",
      result: preview.rootFailure == nil ? "succeeded" : "failed",
      acceptedCount: accepted.count,
      warnedCount: warned.count,
      rejectedCount: rejectedCount,
      selectedCount: accepted.count,
      sourceFileCount: sourceIDs.count,
      duration: duration,
      boundedErrorCode: preview.rootFailure.map {
        switch $0 {
        case .unreadableRoot: .unreadableRoot
        case .invalidRoot: .invalidRoot
        case .resourceLimitExceeded: .resourceLimitExceeded
        }
      })
  }

  private static func diagnostic(
    operation: String,
    result: String,
    acceptedCount: Int = 0,
    warnedCount: Int = 0,
    rejectedCount: Int = 0,
    selectedCount: Int = 0,
    sourceFileCount: Int = 0,
    duration: Duration? = nil,
    boundedErrorCode: SSHImportBoundedErrorCode? = nil
  ) -> SSHImportDiagnostic {
    SSHImportDiagnostic(
      operation: operation,
      result: result,
      acceptedCount: min(acceptedCount, SSHImportLimits.maxPreviewOutcomes),
      warnedCount: min(warnedCount, SSHImportLimits.maxPreviewOutcomes),
      rejectedCount: min(rejectedCount, SSHImportLimits.maxPreviewOutcomes),
      selectedCount: min(selectedCount, SSHImportLimits.maxPreviewOutcomes),
      sourceFileCount: min(sourceFileCount, SSHImportLimits.maxDistinctFiles),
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
