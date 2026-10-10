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

public struct UploadPickerSession: Identifiable, Sendable {
  public let id: PaneContentID
  public let label: String
  public init(id: PaneContentID, label: String) {
    self.id = id
    self.label = label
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
    case .unconfirmed, .cancelled, .staleSession, .sourceUnavailable, .sourceChanged,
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
  public let phase: Phase
  public let pickerID: UUID
  public let batchID: UUID
  public let fileID: UUID?
  public let attemptID: UUID?
  public let session: PaneContentID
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
    session: PaneContentID,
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
    duration: TimeInterval
  ) {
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

@MainActor @Observable
public final class UploadPickerModel {
  public let id = UUID()
  public var sessions: [UploadPickerSession] = []
  public var sessionID: PaneContentID?
  public var localRoot = FileManager.default.homeDirectoryForCurrentUser.path
  public var remoteRoot = ""
  public var destination = ""
  public var localChildren: [String: [UploadPickerEntry]] = [:]
  public var remoteChildren: [String: [UploadPickerEntry]] = [:]
  public var localFilters = FileTreeFilters()
  public var remoteFilters = FileTreeFilters()
  public var localExpanded: Set<String> = []
  public var remoteExpanded: Set<String> = []
  public var selected: [String: UploadPickerEntry] = [:]
  public var localErrors: [String: String] = [:]
  public var remoteErrors: [String: String] = [:]
  public var sessionError: String?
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
  public var observation: (@MainActor (UploadPickerObservation) -> Void)?
  public var close: @MainActor () -> Void = {}
  public let originWindowID: String?
  private let listLocal: @Sendable (String) async throws -> [UploadPickerEntry]
  private let selectSession: @MainActor (PaneContentID) async throws -> String
  private let listRemote: @MainActor (String) async throws -> [UploadPickerEntry]
  private let transfer:
    @MainActor (
      UploadPickerEntry, String, UUID, SSHFileUploadCollisionPolicy,
      @escaping @Sendable (Int64) async -> Void, @escaping @Sendable () async -> Void
    ) async throws -> SSHFileUploadResult
  public private(set) var batchID = UUID()
  public private(set) var resetting = false
  private let resetLocalSources: @Sendable () async -> Void
  public var revealedAttemptID: UUID?
  private var generation = UUID()
  private var localRequests: [String: UUID] = [:]
  private var remoteRequests: [String: UUID] = [:]
  private var anchor: String?
  private var batchTask: Task<Void, Never>?
  private var fileIDs: [String: UUID] = [:]
  private var attemptTransferred: Int64 = 0
  private var frozenDestination = ""
  private var frozenSession: PaneContentID?
  private var frozenPolicy = SSHFileUploadCollisionPolicy.keepBoth

  public init(
    originWindowID: String?,
    listLocal: @escaping @Sendable (String) async throws -> [UploadPickerEntry],
    resetLocalSources: @escaping @Sendable () async -> Void = {},
    selectSession: @escaping @MainActor (PaneContentID) async throws -> String,
    listRemote: @escaping @MainActor (String) async throws -> [UploadPickerEntry],
    transfer:
      @escaping @MainActor (
        UploadPickerEntry, String, UUID, SSHFileUploadCollisionPolicy,
        @escaping @Sendable (Int64) async -> Void, @escaping @Sendable () async -> Void
      ) async throws -> SSHFileUploadResult
  ) {
    self.originWindowID = originWindowID
    self.listLocal = listLocal
    self.resetLocalSources = resetLocalSources
    self.selectSession = selectSession
    self.listRemote = listRemote
    self.transfer = transfer
  }

  public var selectedBytes: Int64 { selected.values.reduce(0) { $0 + $1.size } }
  public var canUpload: Bool {
    !running && !resetting && results.isEmpty && !selected.isEmpty && sessionID != nil
      && sessionError == nil && !destination.isEmpty && remoteChildren[destination] != nil
      && remoteErrors[destination] == nil
  }
  public var retryable: [UploadPickerResult] { results.filter(\.canRetry) }

  public func visibleLocalEntries(_ path: String) -> [UploadPickerEntry] {
    filtered(localChildren[path] ?? [], using: localFilters)
  }

  public func visibleRemoteEntries(_ path: String) -> [UploadPickerEntry] {
    filtered(remoteChildren[path] ?? [], using: remoteFilters)
  }

  public func flattenedLocal(_ path: String) -> [UploadPickerEntry] {
    visibleLocalEntries(path).flatMap { entry in
      [entry] + (entry.isDirectory && localExpanded.contains(entry.path)
        ? flattenedLocal(entry.path) : [])
    }
  }

  private func filtered(_ entries: [UploadPickerEntry], using filters: FileTreeFilters)
    -> [UploadPickerEntry]
  {
    entries.filter {
      (filters.showHiddenDotfiles || !FileTreePolicy.isHiddenDotfile($0.name))
        && (filters.showStaticNoise || !FileTreePolicy.isStaticNoiseName($0.name))
    }
  }

  public func chooseSession(_ id: PaneContentID, initialDestination: String? = nil) {
    guard !running && !resetting && results.isEmpty else { return }
    sessionID = id
    generation = UUID()
    let request = generation
    destination = ""
    remoteRoot = ""
    remoteChildren = [:]
    remoteRequests = [:]
    remoteErrors = [:]
    remoteExpanded = []
    sessionError = "Loading remote home…"
    Task {
      do {
        let home = try await selectSession(id)
        guard request == generation else { return }
        remoteRoot = initialDestination ?? home
        destination = remoteRoot
        sessionError = nil
        loadRemote(remoteRoot, generation: request)
      } catch {
        guard request == generation else { return }
        sessionError =
          (error as? SSHFileUploadError)?.uploadPickerMessage ?? error.localizedDescription
      }
    }
  }

  public func loadLocal(_ path: String) {
    guard !running && !resetting else { return }
    let request = UUID()
    localRequests[path] = request
    localErrors[path] = nil
    Task {
      do {
        let children = try await listLocal(path)
        guard localRequests[path] == request else { return }
        localChildren[path] = children
      } catch {
        guard localRequests[path] == request else { return }
        localErrors[path] = error.localizedDescription
      }
    }
  }
  public func expandLocal(_ path: String) {
    if localExpanded.remove(path) == nil {
      localExpanded.insert(path)
      loadLocal(path)
    }
  }
  public func navigateLocal(_ path: String) {
    localRoot = path
    loadLocal(path)
  }
  public func expandRemote(_ path: String) {
    guard !running else { return }
    destination = path
    if remoteExpanded.remove(path) == nil { remoteExpanded.insert(path) }
    let request = generation
    loadRemote(path, generation: request)
  }
  public func navigateRemote(_ path: String) {
    guard !running else { return }
    remoteRoot = path
    destination = path
    let request = generation
    loadRemote(path, generation: request)
  }
  private func loadRemote(_ path: String, generation request: UUID) {
    guard request == generation else { return }
    let session = sessionID
    let listingID = UUID()
    remoteRequests[path] = listingID
    remoteErrors[path] = nil
    Task {
      do {
        let children = try await listRemote(path)
        guard request == generation, session == sessionID, remoteRequests[path] == listingID else {
          return
        }
        remoteChildren[path] = children
      } catch {
        guard request == generation, session == sessionID, remoteRequests[path] == listingID else {
          return
        }
        remoteErrors[path] =
          (error as? SSHFileUploadError)?.uploadPickerMessage ?? error.localizedDescription
        remoteChildren[path] = nil
      }
    }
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
    guard canUpload, let sessionID else { return }
    frozenDestination = destination
    frozenSession = sessionID
    frozenPolicy = collisionPolicy
    start(selected.values.sorted { $0.path < $1.path })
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
    localRequests = [:]
    await resetLocalSources()
    // Keep the scrolled tree intact until fresh source captures and listings are ready.
    var refreshed: [String: [UploadPickerEntry]] = [:]
    var errors: [String: String] = [:]
    for path in localExpanded.union([localRoot]) {
      do { refreshed[path] = try await listLocal(path) }
      catch { errors[path] = error.localizedDescription }
    }
    localChildren = refreshed
    localErrors = errors
    batchID = UUID()
    fileIDs = [:]
    selected = [:]
    results = []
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
    frozenSession = nil
    batchTask = nil
    resetting = false
  }

  public func cancel() {
    cancelling = true
    batchTask?.cancel()
  }
  public func shutdown() async {
    cancel()
    await batchTask?.value
  }

  private func start(_ files: [UploadPickerEntry]) {
    guard let session = frozenSession else { return }
    running = true
    cancelling = false
    completedCount = 0
    transferred = 0
    batchCount = files.count
    batchBytes = files.reduce(0) { $0 + $1.size }
    let request = generation
    let uploadedDestination = frozenDestination
    let batch = batchID
    let started = Date()
    emit(.batchStarted, batch: batch, session: session, started: started)
    batchTask = Task {
      var completedBytes: Int64 = 0
      var uploaded = false
      for file in files {
        let fileID = fileIDs[file.path] ?? UUID()
        fileIDs[file.path] = fileID
        let attempt = UUID()
        let attemptStarted = Date()
        currentName = file.name
        attemptTransferred = 0
        finalizing = false
        emit(
          .attemptStarted, batch: batch, session: session, file: file, attempt: attempt,
          started: attemptStarted)
        var result: SSHFileUploadResult?
        var failure: SSHFileUploadError?
        do {
          try Task.checkCancellation()
          let base = completedBytes
          result = try await transfer(
            file, frozenDestination, attempt, frozenPolicy,
            { [weak self] bytes in
              await self?.progress(
                bytes, base: base, batch: batch, session: session, file: file,
                attempt: attempt, started: attemptStarted)
            },
            { [weak self] in
              await self?.markFinalizing(
                batch: batch, session: session, file: file,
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
          .outcome, batch: batch, session: session, file: file, attempt: attempt,
          bytes: result?.bytes ?? attemptTransferred, result: result, error: failure,
          started: attemptStarted)
        if failure == .staleSession || failure == .unconfirmed { batchTask?.cancel() }
      }
      running = false
      cancelling = false
      finalizing = false
      emit(.batchEnded, batch: batch, session: session, started: started)
      if uploaded, sessionID == session {
        loadRemote(uploadedDestination, generation: request)
      }
    }
  }
  private func progress(
    _ bytes: Int64, base: Int64, batch: UUID, session: PaneContentID,
    file: UploadPickerEntry, attempt: UUID, started: Date
  ) {
    attemptTransferred = bytes
    transferred = base + bytes
    emit(
      .progress, batch: batch, session: session, file: file, attempt: attempt, bytes: bytes,
      started: started)
  }
  private func markFinalizing(
    batch: UUID, session: PaneContentID, file: UploadPickerEntry, attempt: UUID, started: Date
  ) {
    transferred += file.size - attemptTransferred
    attemptTransferred = file.size
    finalizing = true
    emit(
      .finalizing, batch: batch, session: session, file: file, attempt: attempt, bytes: file.size,
      started: started)
  }
  private func emit(
    _ phase: UploadPickerObservation.Phase, batch: UUID, session: PaneContentID,
    file: UploadPickerEntry? = nil, attempt: UUID? = nil, bytes: Int64? = nil,
    result: SSHFileUploadResult? = nil, error: SSHFileUploadError? = nil, started: Date
  ) {
    observation?(
      UploadPickerObservation(
        phase: phase, pickerID: id, batchID: batch,
        fileID: file.flatMap { fileIDs[$0.path] }, attemptID: attempt, session: session,
        sessionLabel: sessions.first { $0.id == session }?.label ?? "SSH",
        originWindowID: originWindowID, basename: file?.name,
        expectedBytes: file?.size ?? batchBytes,
        bytesTransferred: bytes ?? result?.bytes ?? 0, batchTotalBytes: batchBytes,
        batchTransferredBytes: transferred, batchFileCount: batchCount,
        batchCompletedCount: completedCount,
        destination: frozenDestination, result: result, error: error,
        duration: Date().timeIntervalSince(started)))
  }
}
