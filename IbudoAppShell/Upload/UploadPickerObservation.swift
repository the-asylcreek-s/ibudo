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

/// What one attempt at a ticked folder did.
public struct UploadPickerFolderCounts: Sendable, Equatable {
  public var copied = 0
  public var skipped = 0
  /// Every file and folder with an error.
  public var failed = 0
  public var links = 0

  public init(copied: Int = 0, skipped: Int = 0, failed: Int = 0, links: Int = 0) {
    self.copied = copied
    self.skipped = skipped
    self.failed = failed
    self.links = links
  }

  public var summary: String {
    [
      copied > 0 ? "\(copied) copied" : nil,
      skipped > 0 ? "\(skipped) skipped" : nil,
      failed > 0 ? "\(failed) failed" : nil,
      links > 0 ? Self.skippedLinks(links) : nil,
    ].compactMap { $0 }.joined(separator: " · ")
  }

  static func skippedLinks(_ count: Int) -> String {
    "\(count) \(count == 1 ? "link" : "links") skipped"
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
  public let folder: UploadPickerFolderCounts?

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
    folder: UploadPickerFolderCounts? = nil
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
