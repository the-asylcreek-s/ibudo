import Foundation
import IbudoCore
import Observation

public struct UploadPickerResult: Identifiable, Sendable {
  public let id: UUID
  public let source: UploadPickerEntry
  /// The path from the ticked folder, such as `docs/sub/a.txt`, or the plain name of a ticked file.
  public let name: String
  public let attemptID: UUID
  public let result: SSHFileUploadResult?
  public let error: SSHFileUploadError?
  public var canRetry: Bool {
    guard let error else { return false }
    switch error {
    case .unconfirmed, .cancelled, .staleSession, .staleDestination, .sourceUnavailable, .sourceChanged,
      .sourceNotRegular:
      return false
    default:
      return true
    }
  }
}

public struct UploadPickerCounts: Sendable {
  /// Zero counts are left out, such as in "3 copied · 1 failed · 2 links skipped".
  public let summary: String

  /// Counts files, and folders that could not be created.
  public init(_ results: [UploadPickerResult], links: Int) {
    let files = results.filter { !$0.source.isDirectory }
    func outcome(_ outcome: SSHFileUploadResult.Outcome) -> Int {
      files.filter { $0.result?.outcome == outcome }.count
    }
    let cancelled = files.filter { $0.error == .cancelled }.count
    let notStarted = files.filter { $0.error == .notStarted }.count
    let failed = results.compactMap(\.error).filter { $0 != .cancelled && $0 != .notStarted }.count
    let parts: [(count: Int, label: String)] = [
      (outcome(.uploaded), "copied"), (outcome(.skipped), "skipped"), (failed, "failed"),
      (cancelled, "cancelled"), (notStarted, "not copied"),
      (links, links == 1 ? "link skipped" : "links skipped"),
    ]
    let shown = parts.filter { $0.count > 0 }.map { "\($0.count) \($0.label)" }
    summary = shown.isEmpty ? "0 copied" : shown.joined(separator: " · ")
  }
}

public struct UploadPickerObservation: Sendable {
  public enum Phase: Sendable {
    case batchStarted, attemptStarted, progress, finalizing, outcome, batchEnded
  }
  public let sourceEndpoint: UploadPickerProvenance
  public let destinationEndpoint: UploadPickerProvenance
  public let phase: Phase
  public let pickerID: UUID
  public let batchID: UUID
  public let fileID: UUID?
  public let attemptID: UUID?
  public let session: PaneContentID?
  public let sessionLabel: String
  public let originWindowID: String?
  public let basename: String?
  public let expectedBytes: Int64
  public let bytesTransferred: Int64
  public let batchTotalBytes: Int64
  public let batchTransferredBytes: Int64
  public let batchFileCount: Int
  public let batchCompletedCount: Int
  public let destination: String
  public let result: SSHFileUploadResult?
  public let error: SSHFileUploadError?
  public let duration: TimeInterval
  /// Nil for a ticked file.
  public let folder: UploadPickerCounts?

  public init(
    phase: Phase,
    pickerID: UUID,
    batchID: UUID,
    fileID: UUID?,
    attemptID: UUID?,
    session: PaneContentID?,
    sessionLabel: String,
    originWindowID: String?,
    basename: String?,
    expectedBytes: Int64,
    bytesTransferred: Int64,
    batchTotalBytes: Int64,
    batchTransferredBytes: Int64,
    batchFileCount: Int,
    batchCompletedCount: Int,
    destination: String,
    result: SSHFileUploadResult?,
    error: SSHFileUploadError?,
    duration: TimeInterval,
    sourceEndpoint: UploadPickerProvenance? = nil,
    destinationEndpoint: UploadPickerProvenance? = nil,
    folder: UploadPickerCounts? = nil
  ) {
    self.folder = folder
    self.sourceEndpoint =
      sourceEndpoint ?? UploadPickerProvenance(endpoint: .local, label: "This Mac", path: "")
    self.destinationEndpoint =
      destinationEndpoint
      ?? UploadPickerProvenance(endpoint: session.map(CopyPickerEndpoint.remote) ?? .local, label: sessionLabel, path: destination)
    self.phase = phase
    self.pickerID = pickerID
    self.batchID = batchID
    self.fileID = fileID
    self.attemptID = attemptID
    self.session = session
    self.sessionLabel = sessionLabel
    self.originWindowID = originWindowID
    self.basename = basename
    self.expectedBytes = expectedBytes
    self.bytesTransferred = bytesTransferred
    self.batchTotalBytes = batchTotalBytes
    self.batchTransferredBytes = batchTransferredBytes
    self.batchFileCount = batchFileCount
    self.batchCompletedCount = batchCompletedCount
    self.destination = destination
    self.result = result
    self.error = error
    self.duration = duration
  }
}
