import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore

typealias SSHImportConfigChooser = @MainActor @Sendable () -> URL?
typealias SSHImportPreviewLoader = @Sendable (URL) async -> SSHImportPreview
typealias SSHImportProfileConfirmation =
  @Sendable ([SSHProfile]) async -> SSHImportConfirmationResult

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

  init(
    state: SSHImportPreviewState,
    chooseConfig: @escaping SSHImportConfigChooser,
    loadPreview: @escaping SSHImportPreviewLoader,
    confirmProfiles: @escaping SSHImportProfileConfirmation,
    recordDiagnostic: @escaping @MainActor @Sendable (SSHImportDiagnostic) -> Void = { _ in },
    refreshProfiles: @escaping @MainActor @Sendable () -> Void = {}
  ) {
    self.state = state
    self.chooseConfig = chooseConfig
    self.loadPreview = loadPreview
    self.confirmProfiles = confirmProfiles
    self.recordDiagnostic = recordDiagnostic
    self.refreshProfiles = refreshProfiles
  }

  func beginImport() -> ActionDispatchResult {
    guard importTask == nil else {
      return .succeeded(ActionDispatchReceipt(actionID: "ssh.import_openssh_config"))
    }
    guard let selectedURL = chooseConfig() else {
      recordDiagnostic(Self.diagnostic(operation: "preview", result: "cancelled"))
      return .succeeded(ActionDispatchReceipt(actionID: "ssh.import_openssh_config"))
    }
    importStartedAt = .now
    importTask = Task { [weak self, loadPreview] in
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
  }

  func confirm(_ profiles: [SSHProfile]) async -> SSHImportConfirmationResult {
    let startedAt = ContinuousClock.now
    let result = await confirmProfiles(profiles)
    let resultCode: String
    let errorCode: SSHImportBoundedErrorCode?
    switch result {
    case .succeeded:
      (resultCode, errorCode) = ("succeeded", nil)
      refreshProfiles()
    case .cancelled: (resultCode, errorCode) = ("cancelled", nil)
    case .failure: (resultCode, errorCode) = ("failed", .confirmationFailed)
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
