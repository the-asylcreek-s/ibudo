import Foundation
import IbudoCore
import IbudoDiagnostics

/// What the owner has finished so far, for the merge sheet's step list.
public struct GitHubMergeProgress: Equatable, Sendable {
  public let merged: Bool
  public let completed: Set<GitHubCleanupStep>
  public let failed: Set<GitHubCleanupStep>

  public init(merged: Bool, completed: Set<GitHubCleanupStep>, failed: Set<GitHubCleanupStep>) {
    self.merged = merged
    self.completed = completed
    self.failed = failed
  }
}

public struct GitHubMergeTiming: Sendable {
  @TaskLocal public static var clickAcceptedAt: Date?
  @TaskLocal public static var current: Self?
  @TaskLocal public static var progress: (@Sendable (GitHubMergeProgress) async -> Void)?

  public let operationID: String
  private let span: RuntimeTraceSpan
  private let recorder: RuntimeTraceRecorder

  public init(recorder: RuntimeTraceRecorder) {
    operationID = UUID().uuidString
    self.recorder = recorder
    let acceptedAt = Self.clickAcceptedAt ?? Date()
    span = recorder.startSpan(
      name: "github.merge.click_to_begin", category: .action,
      attributes: ["operation.id": .string(operationID)], startedAt: acceptedAt)
    span.addEvent(name: "github.merge.click_accepted", occurredAt: acceptedAt)
  }

  public func finishWithoutBegin() {
    span.cancel()
  }

  static func read<Value>(
    _ stage: String, isolation: isolated (any Actor)? = #isolation,
    _ operation: () async throws -> Value
  ) async rethrows -> Value {
    let span = current?.span
    let attributes: [String: RuntimeTraceAttributeValue] = ["stage": .string(stage)]
    span?.addEvent(name: "github.merge.validation.started", attributes: attributes)
    defer { span?.addEvent(name: "github.merge.validation.ended", attributes: attributes) }
    return try await operation()
  }

  /// Records a point in the merge after `click_to_begin` has finished, keyed by operation ID.
  public func mark(_ name: String, attributes: [String: RuntimeTraceAttributeValue] = [:]) {
    recorder.startSpan(
      name: name, category: .action,
      attributes: attributes.merging(["operation.id": .string(operationID)]) { _, id in id }
    ).finish()
  }

  func markOwnerPhase(_ status: ServerGitHubMutationStatus) {
    mark(
      "github.merge.owner_phase",
      attributes: [
        "phase": .string(status.phase),
        "result": .string(status.result?.outcome.rawValue ?? "pending"),
      ])
  }

  static func reportProgress(_ status: ServerGitHubMutationStatus) async {
    guard status.kind == .merge, let progress else { return }
    await progress(status.mergeProgress)
  }

  func beginSent(operationID: String, requestID: String) {
    span.addEvent(
      name: "github.merge.begin_sent",
      attributes: ["operation.id": .string(operationID), "request.id": .string(requestID)])
    span.finish()
  }
}

extension ServerGitHubMutationStatus {
  private static let mergedPhases: Set = [
    "confirmed", "metadata_dispatch", "cleanup_pending", "finished",
  ]

  var mergeProgress: GitHubMergeProgress {
    let completed = Set(
      [(GitHubCleanupStep.switchBranch, 1), (.deleteLocalHead, 2), (.deleteRemoteHead, 4)]
        .filter { cleanupCompleted & UInt8($0.1) != 0 }.map(\.0))
    return GitHubMergeProgress(
      merged: result.map { $0.outcome != .notApplied } ?? Self.mergedPhases.contains(phase),
      completed: completed,
      failed: Set(result?.cleanupIssues?.map(\.step) ?? []))
  }
}
