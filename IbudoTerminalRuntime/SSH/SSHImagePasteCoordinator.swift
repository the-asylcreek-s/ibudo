import Foundation
import IbudoCore

public struct SSHImagePasteOrigin: Sendable, Equatable {
  public let paneContentID: PaneContentID
  public let processGeneration: SSHProcessGeneration
  public let workspaceTabID: WorkspaceTabID?
  public let windowID: String?
  public init(
    paneContentID: PaneContentID, processGeneration: SSHProcessGeneration,
    workspaceTabID: WorkspaceTabID?, windowID: String?
  ) {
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
    case originalFiles = "original_files"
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
    let allowed = CharacterSet(
      charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
    return String(
      String.UnicodeScalarView(
        value.unicodeScalars.prefix(96).map {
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
  public let remotePaths: [String]
  public let fileCount: Int
  public var isFilePaste: Bool { clipboardMetadata?.conversion == .originalFiles }
  public let remotePath: String?
  public let diagnosticCode: String?
  public let clipboardMetadata: SSHImagePasteClipboardMetadata?
  public init(
    operationID: UUID, origin: SSHImagePasteOrigin, phase: SSHImagePastePhase,
    byteCount: Int, capturedAt: Date, occurredAt: Date,
    remotePath: String? = nil, diagnosticCode: String? = nil,
    clipboardMetadata: SSHImagePasteClipboardMetadata? = nil, remotePaths: [String] = [],
    fileCount: Int = 1
  ) {
    self.operationID = operationID
    self.origin = origin
    self.phase = phase
    self.byteCount = byteCount
    self.capturedAt = capturedAt
    self.occurredAt = occurredAt
    self.remotePaths = remotePaths
    self.fileCount = fileCount
    self.remotePath = remotePath
    self.diagnosticCode = diagnosticCode
    self.clipboardMetadata = clipboardMetadata
  }
}

@MainActor
final class SSHImagePasteCoordinator {
  typealias Upload = @Sendable (Data, SSHImagePasteOrigin, String) async throws -> String
  /// Bytes sent so far across everything the operation uploads, and the total it will send. The
  /// total can differ from `byteCount`, which is measured before an image is converted to PNG.
  typealias Progress = @Sendable (_ sent: Int64, _ total: Int64) async -> Void
  struct Operation {
    let id = UUID()
    let origin: SSHImagePasteOrigin
    let byteCount: Int
    let fileCount: Int
    let clipboardMetadata: SSHImagePasteClipboardMetadata?
    let capturedAt = Date()
    let upload: @MainActor (String, @escaping Progress) async throws -> [String]
    let cleanup: @MainActor ([String]) async -> Bool
    let isCurrent: @MainActor () -> Bool
    let deliver: @MainActor (String) -> Bool
    var complete: @MainActor () async -> Void = {}
    var stagedBatch = false
    var quotePaths = false
    /// Takes the failure's diagnostic code.
    var onFailure: @MainActor (String) -> Void = { _ in }
    /// Set for a paste that outlives its view: it ended undelivered without an error of its own.
    var onAbandoned: (@MainActor (_ lostConnection: Bool) -> Void)?
  }
  var observer: (@MainActor (SSHImagePasteEvent) -> Void)?
  var loadingObserver: (@MainActor (PaneContentID, Bool) -> Void)?
  /// Upload percent (0...100) of the pane's active operation; nil once it ends.
  var progressObserver: (@MainActor (PaneContentID, Int?) -> Void)?
  private var reportedPercent: [PaneContentID: Int] = [:]
  private var queues: [PaneContentID: [Operation]] = [:]
  private var active: [PaneContentID: (Operation, Task<Void, Never>)] = [:]

  func isLoading(_ pane: PaneContentID) -> Bool {
    active[pane] != nil || queues[pane]?.isEmpty == false
  }

  func canCapture(in pane: PaneContentID) -> Bool {
    (queues[pane]?.count ?? 0) < 4
  }

  func enqueue(
    origin: SSHImagePasteOrigin, bytes: Data,
    clipboardMetadata: SSHImagePasteClipboardMetadata? = nil, upload: @escaping Upload,
    isCurrent: @escaping @MainActor () -> Bool, deliver: @escaping @MainActor (String) -> Bool
  ) {
    let operation = Operation(
      origin: origin, byteCount: bytes.count, fileCount: 1, clipboardMetadata: clipboardMetadata,
      upload: { timestamp, _ in [try await upload(bytes, origin, timestamp)] }, cleanup: { _ in true },
      isCurrent: isCurrent, deliver: deliver)
    enqueue(operation)
  }

  func enqueueFiles(
    origin: SSHImagePasteOrigin, files: [SSHLocalUploadFile],
    clipboardMetadata: SSHImagePasteClipboardMetadata,
    upload: @escaping @MainActor (String) async throws -> [String],
    cleanup: @escaping @MainActor ([String]) async -> Bool,
    isCurrent: @escaping @MainActor () -> Bool, deliver: @escaping @MainActor (String) -> Bool
  ) {
    enqueue(
      Operation(
        origin: origin, byteCount: files.reduce(0) { $0 + Int($1.size) },
        fileCount: files.count, clipboardMetadata: clipboardMetadata,
        upload: { timestamp, _ in try await upload(timestamp) }, cleanup: cleanup,
        isCurrent: isCurrent, deliver: deliver))
  }

  func enqueue(_ operation: Operation) {
    let origin = operation.origin
    emit(operation, .captured)
    let wasLoading = isLoading(origin.paneContentID)
    queues[origin.paneContentID, default: []].append(operation)
    if !wasLoading { loadingObserver?(origin.paneContentID, true) }
    emit(operation, .queued)
    startNext(origin.paneContentID)
  }

  func reject(
    origin: SSHImagePasteOrigin, clipboardMetadata: SSHImagePasteClipboardMetadata? = nil,
    code: String = SSHImagePasteError.unsupportedImage.rawValue
  ) {
    let operation = Operation(
      origin: origin, byteCount: 0, fileCount: 0, clipboardMetadata: clipboardMetadata,
      upload: { _, _ in [] }, cleanup: { _ in true }, isCurrent: { true },
      deliver: { _ in false })
    emit(operation, .captured)
    emit(operation, .failed, code: code)
  }

  func cancel(_ pane: PaneContentID) {
    let queued = queues.removeValue(forKey: pane) ?? []
    for operation in queued { emit(operation, .cancelled) }
    active[pane]?.1.cancel()
    // Told now, not when the upload returns: by then the pane of an exited shell can be gone.
    // An active paste that already arrived has no report left, but the queued ones are still lost.
    (takeAbandonReport(pane) ?? queued.first?.onAbandoned)?(false)
  }

  /// Hands out the active paste's report once: after that it has arrived or the user knows.
  private func takeAbandonReport(_ pane: PaneContentID) -> (@MainActor (Bool) -> Void)? {
    defer { active[pane]?.0.onAbandoned = nil }
    return active[pane]?.0.onAbandoned
  }

  private func startNext(_ pane: PaneContentID) {
    guard active[pane] == nil, var queue = queues[pane], !queue.isEmpty else { return }
    let operation = queue.removeFirst()
    queues[pane] = queue.isEmpty ? nil : queue
    let task = Task { [weak self] in
      guard let self else { return }
      var paths: [String] = []
      do {
        try Task.checkCancellation()
        guard operation.isCurrent() else { throw CancellationError() }
        self.emit(operation, .uploading)
        paths = try await operation.upload(
          SSHImagePasteTransfer.timestamp(operation.capturedAt),
          { [weak self] sent, total in await self?.reportProgress(sent, of: total, for: operation) })
        let uploadedPath =
          operation.quotePaths || operation.clipboardMetadata?.conversion == .originalFiles
          ? paths.map(SSHImagePasteTransfer.quote).joined(separator: " ") : paths[0]
        self.emit(operation, .acknowledged, paths: paths)
        try Task.checkCancellation()
        guard operation.isCurrent() else { throw CancellationError() }
        self.emit(operation, .delivering, paths: paths)
        // Observer callbacks may close or replace the originating pane.
        guard operation.isCurrent(), !Task.isCancelled else { throw CancellationError() }
        guard operation.deliver(uploadedPath) else { throw SSHImagePasteError.deliveryFailed }
        _ = self.takeAbandonReport(pane)
        await operation.complete()
        self.emit(operation, .succeeded, paths: paths)
      } catch {
        var cleanupFailed = false
        let lost = operation.onAbandoned != nil && Self.isLostConnection(error)
        let cancelled =
          lost || error is CancellationError || Task.isCancelled || !operation.isCurrent()
        if !paths.isEmpty,
          operation.stagedBatch
            || (cancelled && operation.clipboardMetadata?.conversion == .originalFiles)
        {
          cleanupFailed = !(await operation.cleanup(paths))
          paths = []
        }
        let report = self.takeAbandonReport(pane)
        if cancelled {
          cleanupFailed = cleanupFailed || (error as? SSHFilePasteFailure)?.cleanupFailed == true
          self.emit(
            operation, .cancelled, paths: paths,
            code: cleanupFailed ? "file_paste_cleanup_failed" : nil)
          if let report {
            // One report covers the queued pastes that cannot arrive either.
            self.queues[pane]?.removeAll { lost || !$0.isCurrent() }
            report(lost)
          }
        } else {
          let code = SSHImagePasteTransfer.diagnosticCode(
            cleanupFailed ? SSHFilePasteFailure(cause: error, cleanupFailed: true) : error)
          // A viewer that `cancel` already told hears nothing more.
          if operation.onAbandoned == nil || report != nil { operation.onFailure(code) }
          self.emit(operation, .failed, paths: paths, code: code)
        }
      }
      if self.reportedPercent.removeValue(forKey: pane) != nil { self.progressObserver?(pane, nil) }
      self.active.removeValue(forKey: pane)
      self.startNext(pane)
      if !self.isLoading(pane) { self.loadingObserver?(pane, false) }
    }
    active[pane] = (operation, task)
  }

  /// The owner never answered, as opposed to refusing the request.
  private static func isLostConnection(_ error: Error) -> Bool {
    if let batch = error as? SSHFilePasteFailure { return isLostConnection(batch.cause) }
    switch error as? ServerServiceError {
    case .disconnected, .transport, .timeout: return true
    default: break
    }
    switch error as? SSHFileUploadError {
    case .destinationUnavailable, .idleTimeout, .unconfirmed: return true
    default: return false
    }
  }

  /// Callbacks arrive off the main actor, so one can land after its operation has ended.
  private func reportProgress(_ sent: Int64, of total: Int64, for operation: Operation) {
    let pane = operation.origin.paneContentID
    guard active[pane]?.0.id == operation.id, total > 0 else { return }
    let percent = Int(max(0, min(100, sent * 100 / total)))
    guard reportedPercent[pane] != percent else { return }
    reportedPercent[pane] = percent
    progressObserver?(pane, percent)
  }

  private func emit(
    _ operation: Operation, _ phase: SSHImagePastePhase, paths: [String] = [], code: String? = nil
  ) {
    observer?(
      SSHImagePasteEvent(
        operationID: operation.id, origin: operation.origin, phase: phase,
        byteCount: operation.byteCount, capturedAt: operation.capturedAt, occurredAt: Date(),
        remotePath: paths.first, diagnosticCode: code,
        clipboardMetadata: operation.clipboardMetadata,
        remotePaths: paths, fileCount: operation.fileCount))
  }
}
