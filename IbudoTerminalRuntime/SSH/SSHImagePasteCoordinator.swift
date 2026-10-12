import Foundation
import IbudoCore

public struct SSHImagePasteOrigin: Sendable, Equatable {
  public let paneContentID: PaneContentID
  public let processGeneration: SSHProcessGeneration
  public let workspaceTabID: WorkspaceTabID?
  public let windowID: String?
  public init(paneContentID: PaneContentID, processGeneration: SSHProcessGeneration,
              workspaceTabID: WorkspaceTabID?, windowID: String?) {
    self.paneContentID = paneContentID
    self.processGeneration = processGeneration
    self.workspaceTabID = workspaceTabID
    self.windowID = windowID
  }
}

public enum SSHImagePastePhase: String, Sendable {
  case captured, queued, uploading, acknowledged, delivering, succeeded, failed, cancelled
}

public struct SSHImagePasteClipboardMetadata: Sendable, Equatable {
  public enum Conversion: String, Sendable {
    case originalPNG = "original_png"
    case convertedToPNG = "converted_to_png"
    case unsupported
  }
  public let offeredTypes: String
  public let sourceType: String?
  public let conversion: Conversion

  public init(offeredTypes: [String], sourceType: String? = nil, conversion: Conversion) {
    self.offeredTypes = offeredTypes.prefix(8).map(Self.sanitizeType).joined(separator: ",")
    self.sourceType = sourceType.map(Self.sanitizeType)
    self.conversion = conversion
  }

  private static func sanitizeType(_ value: String) -> String {
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
    return String(String.UnicodeScalarView(value.unicodeScalars.prefix(96).map {
      allowed.contains($0) ? $0 : "_"
    }))
  }
}

public struct SSHImagePasteEvent: Sendable {
  public let operationID: UUID
  public let origin: SSHImagePasteOrigin
  public let phase: SSHImagePastePhase
  public let byteCount: Int
  public let capturedAt: Date
  public let occurredAt: Date
  public let remotePath: String?
  public let diagnosticCode: String?
  public let clipboardMetadata: SSHImagePasteClipboardMetadata?
  public init(operationID: UUID, origin: SSHImagePasteOrigin, phase: SSHImagePastePhase,
              byteCount: Int, capturedAt: Date, occurredAt: Date,
              remotePath: String? = nil, diagnosticCode: String? = nil,
              clipboardMetadata: SSHImagePasteClipboardMetadata? = nil) {
    self.operationID = operationID
    self.origin = origin
    self.phase = phase
    self.byteCount = byteCount
    self.capturedAt = capturedAt
    self.occurredAt = occurredAt
    self.remotePath = remotePath
    self.diagnosticCode = diagnosticCode
    self.clipboardMetadata = clipboardMetadata
  }
}

@MainActor
final class SSHImagePasteCoordinator {
  typealias Upload = @Sendable (Data, SSHImagePasteOrigin, String) async throws -> String
  struct Operation {
    let id = UUID()
    let origin: SSHImagePasteOrigin
    let bytes: Data
    let clipboardMetadata: SSHImagePasteClipboardMetadata?
    let capturedAt = Date()
    let upload: Upload
    let isCurrent: @MainActor () -> Bool
    let deliver: @MainActor (String) -> Bool
  }
  var observer: (@MainActor (SSHImagePasteEvent) -> Void)?
  private var queues: [PaneContentID: [Operation]] = [:]
  private var active: [PaneContentID: (Operation, Task<Void, Never>)] = [:]

  func enqueue(
    origin: SSHImagePasteOrigin, bytes: Data,
    clipboardMetadata: SSHImagePasteClipboardMetadata? = nil, upload: @escaping Upload,
    isCurrent: @escaping @MainActor () -> Bool, deliver: @escaping @MainActor (String) -> Bool
  ) {
    let operation = Operation(
      origin: origin, bytes: bytes, clipboardMetadata: clipboardMetadata, upload: upload, isCurrent: isCurrent, deliver: deliver)
    emit(operation, .captured)
    queues[origin.paneContentID, default: []].append(operation)
    emit(operation, .queued)
    startNext(origin.paneContentID)
  }

  func reject(origin: SSHImagePasteOrigin, clipboardMetadata: SSHImagePasteClipboardMetadata? = nil) {
    let operation = Operation(
      origin: origin, bytes: Data(), clipboardMetadata: clipboardMetadata, upload: { _, _, _ in "" }, isCurrent: { true },
      deliver: { _ in false })
    emit(operation, .captured)
    emit(operation, .failed, code: SSHImagePasteError.unsupportedImage.rawValue)
  }

  func cancel(_ pane: PaneContentID) {
    for operation in queues.removeValue(forKey: pane) ?? [] { emit(operation, .cancelled) }
    active[pane]?.1.cancel()
  }

  private func startNext(_ pane: PaneContentID) {
    guard active[pane] == nil, var queue = queues[pane], !queue.isEmpty else { return }
    let operation = queue.removeFirst()
    queues[pane] = queue.isEmpty ? nil : queue
    let task = Task { [weak self] in
      guard let self else { return }
      var path: String?
      do {
        try Task.checkCancellation()
        guard operation.isCurrent() else { throw CancellationError() }
        self.emit(operation, .uploading)
        let uploadedPath = try await operation.upload(
          operation.bytes, operation.origin, SSHImagePasteTransfer.timestamp(operation.capturedAt))
        path = uploadedPath
        self.emit(operation, .acknowledged, path: path)
        try Task.checkCancellation()
        guard operation.isCurrent() else { throw CancellationError() }
        self.emit(operation, .delivering, path: path)
        // Observer callbacks may close or replace the originating pane.
        guard operation.isCurrent(), !Task.isCancelled else { throw CancellationError() }
        guard operation.deliver(uploadedPath) else { throw SSHImagePasteError.deliveryFailed }
        self.emit(operation, .succeeded, path: path)
      } catch {
        let cancelled = error is CancellationError || Task.isCancelled || !operation.isCurrent()
        self.emit(
          operation, cancelled ? .cancelled : .failed, path: path,
          code: cancelled
            ? nil
            : (error as? SSHImagePasteError)?.rawValue ?? SSHImagePasteError.uploadFailed.rawValue)
      }
      self.active.removeValue(forKey: pane)
      self.startNext(pane)
    }
    active[pane] = (operation, task)
  }

  private func emit(
    _ operation: Operation, _ phase: SSHImagePastePhase, path: String? = nil, code: String? = nil
  ) {
    observer?(
      SSHImagePasteEvent(
        operationID: operation.id, origin: operation.origin, phase: phase,
        byteCount: operation.bytes.count, capturedAt: operation.capturedAt, occurredAt: Date(),
        remotePath: path, diagnosticCode: code, clipboardMetadata: operation.clipboardMetadata))
  }
}
