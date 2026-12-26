import Foundation
import IbudoCore
import Observation

@MainActor @Observable
public final class UploadPickerModel {
  public let id = UUID()
  public let endpoints: CopyPickerEndpoints
  public var launchDestinationFolder: String?
  public let source: UploadPickerBrowser
  public let target: UploadPickerBrowser
  public var selected: [String: UploadPickerEntry] = [:]
  public var collisionPolicy: SSHFileUploadCollisionPolicy = .keepBoth
  public private(set) var running = false
  public private(set) var cancelling = false
  public private(set) var results: [UploadPickerResult] = []
  public private(set) var currentName = ""
  public private(set) var transferred: Int64 = 0
  public private(set) var completedCount = 0
  public private(set) var batchCount = 0
  public private(set) var batchBytes: Int64 = 0
  public private(set) var finalizing = false
  public private(set) var batchID = UUID()
  public private(set) var resetting = false
  public var revealedAttemptID: UUID?
  public var observation: (@MainActor (UploadPickerObservation) -> Void)?
  public var close: @MainActor () -> Void = {}
  public let originWindowID: String?
  private let resetSources: @MainActor () async -> Void
  private let prepare:
    @MainActor (UploadPickerEndpoint, UploadPickerEndpoint, String, [UploadPickerEntry]) async ->
      [String: SSHFileUploadError]
  private let transfer:
    @MainActor (
      UploadPickerEntry, String, UUID, SSHFileUploadCollisionPolicy,
      @escaping @Sendable (Int64) async -> Void, @escaping @Sendable () async -> Void
    ) async throws -> SSHFileUploadResult
  private var anchor: String?
  private var batchTask: Task<Void, Never>?
  private var fileIDs: [String: UUID] = [:]
  private var attemptTransferred: Int64 = 0
  private var frozenDestination = ""
  private var frozenSource: UploadPickerProvenance?
  private var frozenTarget: UploadPickerProvenance?
  private var frozenPolicy = SSHFileUploadCollisionPolicy.keepBoth
  private var captureFailures: [String: SSHFileUploadError] = [:]

  public init(
    originWindowID: String?,
    endpoints: CopyPickerEndpoints,
    home: @escaping @MainActor (UploadPickerSide, UploadPickerEndpoint) async throws -> String,
    list:
      @escaping @MainActor (UploadPickerSide, UploadPickerEndpoint, String) async throws ->
      UploadPickerListing,
    create: @escaping @MainActor (UploadPickerEndpoint, String) async throws -> Void = { _, _ in
      throw SSHFileUploadError.destinationUnavailable
    },
    resetSources: @escaping @MainActor () async -> Void = {},
    prepare:
      @escaping @MainActor (UploadPickerEndpoint, UploadPickerEndpoint, String, [UploadPickerEntry])
      async -> [String: SSHFileUploadError] = { _, _, _, _ in [:] },
    transfer:
      @escaping @MainActor (
        UploadPickerEntry, String, UUID, SSHFileUploadCollisionPolicy,
        @escaping @Sendable (Int64) async -> Void, @escaping @Sendable () async -> Void
      ) async throws -> SSHFileUploadResult
  ) {
    self.originWindowID = originWindowID
    self.endpoints = endpoints
    source = UploadPickerBrowser(
      home: { try await home(.source, $0) }, list: { try await list(.source, $0, $1) })
    target = UploadPickerBrowser(
      home: { try await home(.destination, $0) }, list: { try await list(.destination, $0, $1) },
      create: create)
    self.resetSources = resetSources
    self.prepare = prepare
    self.transfer = transfer
  }

  public var selectedBytes: Int64 { selected.values.reduce(0) { $0 + $1.size } }
  public var direction: String { label(source.endpoint) + " → " + label(target.endpoint) }
  public var pairDisabledReason: String? {
    endpoints.disabledReason(source: source.endpoint, destination: target.endpoint)
  }
  public var canUpload: Bool {
    !running && !resetting && results.isEmpty && !selected.isEmpty && pairDisabledReason == nil
      && source.error == nil && target.error == nil && !target.folder.isEmpty
      && target.children[target.folder] != nil && target.errors[target.folder] == nil
      && target.newFolder == nil
  }
  public var retryable: [UploadPickerResult] {
    // A retry reuses the batch's pinned session and destination, which a stale result shows is gone.
    guard !results.contains(where: { $0.error == .staleDestination || $0.error == .staleSession })
    else { return [] }
    return results.filter { $0.canRetry && captureFailures[$0.source.path] == nil }
  }
  public func label(_ endpoint: UploadPickerEndpoint) -> String {
    endpoints[endpoint]?.label ?? "Unavailable endpoint"
  }
  private func provenance(_ browser: UploadPickerBrowser, path: String) -> UploadPickerProvenance {
    UploadPickerProvenance(
      endpoint: browser.endpoint, label: label(browser.endpoint),
      profileID: endpoints[browser.endpoint]?.profileID, path: path)
  }
  public func chooseSource(_ endpoint: UploadPickerEndpoint) {
    guard !running, !resetting, results.isEmpty else { return }
    selected = [:]
    anchor = nil
    source.choose(endpoint)
    resetting = true
    Task {
      await resetSources()
      resetting = false
    }
  }
  public func chooseDestination(
    _ endpoint: UploadPickerEndpoint, initialFolder: String? = nil, requiresSelection: Bool = false
  ) {
    guard !running, !resetting, results.isEmpty else { return }
    if target.endpoint != endpoint { launchDestinationFolder = nil }
    target.choose(endpoint, initialFolder: initialFolder, requiresSelection: requiresSelection)
  }
  public func select(
    _ entry: UploadPickerEntry, visible: [UploadPickerEntry], command: Bool, shift: Bool
  ) {
    guard !running && !resetting && results.isEmpty && !entry.isDirectory else { return }
    if shift, let anchor, let start = visible.firstIndex(where: { $0.path == anchor }),
      let end = visible.firstIndex(where: { $0.path == entry.path })
    {
      for item in visible[min(start, end)...max(start, end)] where !item.isDirectory {
        selected[item.path] = item
      }
    } else if command {
      if selected.removeValue(forKey: entry.path) == nil { selected[entry.path] = entry }
      anchor = entry.path
    } else {
      // Replace this folder's selection while retaining selections in other folders.
      let folder = (entry.path as NSString).deletingLastPathComponent
      for item in visible where (item.path as NSString).deletingLastPathComponent == folder {
        selected[item.path] = nil
      }
      selected[entry.path] = entry
      anchor = entry.path
    }
  }

  public func upload() {
    guard canUpload else { return }
    _ = startTransfer(
      files: selected.values.sorted { $0.path < $1.path },
      destination: target.folder, policy: collisionPolicy)
  }

  @discardableResult
  public func startTransfer(
    files: [UploadPickerEntry], destination: String, policy: SSHFileUploadCollisionPolicy
  ) -> UUID? {
    guard !running, !resetting, results.isEmpty, pairDisabledReason == nil,
      !files.isEmpty, Set(files.map(\.path)).count == files.count, !destination.isEmpty
    else { return nil }
    frozenDestination = destination
    frozenSource = provenance(source, path: source.root)
    frozenTarget = provenance(target, path: destination)
    frozenPolicy = policy
    start(files, capture: true)
    return batchID
  }
  public func retryFailed() {
    guard !running, !resetting, !retryable.isEmpty else { return }
    let files = retryable.map(\.source)
    let paths = Set(files.map(\.path))
    results.removeAll { paths.contains($0.source.path) }
    start(files)
  }
  public func uploadMore() async {
    guard !running, !resetting, !results.isEmpty else { return }
    resetting = true
    await resetSources()
    await source.refresh()
    batchID = UUID()
    fileIDs = [:]
    selected = [:]
    results = []
    captureFailures = [:]
    revealedAttemptID = nil
    anchor = nil
    currentName = ""
    transferred = 0
    attemptTransferred = 0
    completedCount = 0
    batchCount = 0
    batchBytes = 0
    finalizing = false
    cancelling = false
    frozenDestination = ""
    frozenSource = nil
    frozenTarget = nil
    batchTask = nil
    resetting = false
  }
  public func cancel() {
    guard running else { return }
    cancelling = true
    batchTask?.cancel()
  }
  public func shutdown() async {
    cancel()
    await batchTask?.value
  }

  private func start(_ files: [UploadPickerEntry], capture: Bool = false) {
    guard let frozenSource, let frozenTarget else { return }
    running = true
    cancelling = false
    completedCount = 0
    transferred = 0
    batchCount = files.count
    batchBytes = files.reduce(0) { $0 + $1.size }
    let uploadedDestination = frozenDestination
    let batch = batchID
    let started = Date()
    emit(.batchStarted, batch: batch, started: started)
    batchTask = Task {
      if capture {
        captureFailures = await prepare(
          frozenSource.endpoint, frozenTarget.endpoint, frozenDestination, files)
      }
      var completedBytes: Int64 = 0
      var uploaded = false
      var stopped = false
      for file in files {
        let fileID = fileIDs[file.path] ?? UUID()
        fileIDs[file.path] = fileID
        let attempt = UUID()
        let attemptStarted = Date()
        currentName = file.name
        attemptTransferred = 0
        finalizing = false
        emit(
          .attemptStarted, batch: batch, file: file, attempt: attempt,
          started: attemptStarted)
        var result: SSHFileUploadResult?
        var failure: SSHFileUploadError?
        do {
          try Task.checkCancellation()
          if stopped { throw SSHFileUploadError.notStarted }
          if let error = captureFailures[file.path] { throw error }
          let base = completedBytes
          result = try await transfer(
            file, frozenDestination, attempt, frozenPolicy,
            { [weak self] bytes in
              await self?.progress(
                bytes, base: base, batch: batch, file: file,
                attempt: attempt, started: attemptStarted)
            },
            { [weak self] in
              await self?.markFinalizing(
                batch: batch, file: file,
                attempt: attempt, started: attemptStarted)
            })
        } catch {
          failure =
            error as? SSHFileUploadError
            ?? (Task.isCancelled ? .cancelled : .remote(error.localizedDescription))
        }
        if result?.outcome == .uploaded { uploaded = true }
        results.append(
          UploadPickerResult(
            id: fileID, source: file, attemptID: attempt, result: result, error: failure))
        completedCount += 1
        completedBytes += result?.bytes ?? attemptTransferred
        transferred = completedBytes
        emit(
          .outcome, batch: batch, file: file, attempt: attempt,
          bytes: result?.bytes ?? attemptTransferred, result: result, error: failure,
          started: attemptStarted)
        if failure == .staleSession || failure == .unconfirmed || failure == .staleDestination {
          stopped = true
        }
      }
      running = false
      cancelling = false
      finalizing = false
      emit(.batchEnded, batch: batch, started: started)
      if uploaded, target.endpoint == frozenTarget.endpoint {
        target.load(uploadedDestination)
      }
    }
  }
  private func progress(
    _ bytes: Int64, base: Int64, batch: UUID,
    file: UploadPickerEntry, attempt: UUID, started: Date
  ) {
    attemptTransferred = bytes
    transferred = base + bytes
    emit(
      .progress, batch: batch, file: file, attempt: attempt, bytes: bytes,
      started: started)
  }
  private func markFinalizing(
    batch: UUID, file: UploadPickerEntry, attempt: UUID, started: Date
  ) {
    transferred += file.size - attemptTransferred
    attemptTransferred = file.size
    finalizing = true
    emit(
      .finalizing, batch: batch, file: file, attempt: attempt, bytes: file.size,
      started: started)
  }
  private func emit(
    _ phase: UploadPickerObservation.Phase, batch: UUID,
    file: UploadPickerEntry? = nil, attempt: UUID? = nil, bytes: Int64? = nil,
    result: SSHFileUploadResult? = nil, error: SSHFileUploadError? = nil, started: Date
  ) {
    observation?(
      UploadPickerObservation(
        phase: phase, pickerID: id, batchID: batch,
        fileID: file.flatMap { fileIDs[$0.path] }, attemptID: attempt,
        session: frozenTarget?.endpoint.paneID ?? frozenSource?.endpoint.paneID,
        sessionLabel: (frozenTarget?.endpoint == .local ? frozenSource?.label : frozenTarget?.label)
          ?? "Destination",
        originWindowID: originWindowID, basename: result?.basename ?? file?.name,
        expectedBytes: file?.size ?? batchBytes,
        bytesTransferred: bytes ?? result?.bytes ?? 0, batchTotalBytes: batchBytes,
        batchTransferredBytes: transferred, batchFileCount: batchCount,
        batchCompletedCount: completedCount,
        destination: frozenDestination, result: result, error: error,
        duration: Date().timeIntervalSince(started),
        sourceEndpoint: frozenSource.map {
          UploadPickerProvenance(
            endpoint: $0.endpoint, label: $0.label, profileID: $0.profileID,
            path: file?.path ?? $0.path)
        },
        destinationEndpoint: frozenTarget))
  }
}
