import Foundation
import IbudoCore
import Observation

public struct UploadPickerEntry: Identifiable, Sendable {
  public let path: String
  public let name: String
  public let isDirectory: Bool
  public let size: Int64
  public var id: String { path }
  public init(path: String, name: String, isDirectory: Bool, size: Int64) {
    self.path = path
    self.name = name
    self.isDirectory = isDirectory
    self.size = size
  }
}

public struct UploadPickerListing: Sendable {
  public let entries: [UploadPickerEntry]
  /// How many entries the folder holds when `entries` is cut short.
  public let limitedTotal: Int?
  public init(_ entries: [UploadPickerEntry], limitedTotal: Int? = nil) {
    self.entries = entries
    self.limitedTotal = limitedTotal
  }
}

public struct UploadPickerResult: Identifiable, Sendable {
  public let id: UUID
  public let source: UploadPickerEntry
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
    destinationEndpoint: UploadPickerProvenance? = nil
  ) {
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
