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
  /// The names of the ticked folders this batch has created.
  public private(set) var createdFolders: [String] = []
  public var revealedAttemptID: UUID?
  public var observation: (@MainActor (UploadPickerObservation) -> Void)?
  public var close: @MainActor () -> Void = {}
  public let originWindowID: String?
  private let resetSources: @MainActor () async -> Void
  private let create: @MainActor (UploadPickerEndpoint, String) async throws -> Void
  private let prepare:
    @MainActor (UploadPickerEndpoint, UploadPickerEndpoint, String, [UploadPickerEntry]) async ->
      [String: SSHFileUploadError]
  /// Takes a file, the folder it goes into and whether it is part of a ticked folder.
  private let transfer:
    @MainActor (
      UploadPickerEntry, String, Bool, SSHFileUploadCollisionPolicy,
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
  private var items: [CopyItem] = []
  /// Where each source folder of the batch went. A retry copies into these and creates only the rest.
  private var folders: [String: String] = [:]
  private var completedBytes: Int64 = 0
  private var stopped = false
  private var changed = false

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
        UploadPickerEntry, String, Bool, SSHFileUploadCollisionPolicy,
        @escaping @Sendable (Int64) async -> Void, @escaping @Sendable () async -> Void
      ) async throws -> SSHFileUploadResult
  ) {
    self.create = create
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
  public var skippedLinks: Int { items.reduce(0) { $0 + ($1.contents?.links ?? 0) } }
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
    startTransfer(
      items: files.map { CopyItem(entry: $0) }, destination: destination, policy: policy)
  }

  @discardableResult
  public func startTransfer(
    items: [CopyItem], destination: String, policy: SSHFileUploadCollisionPolicy
  ) -> UUID? {
    guard !running, !resetting, results.isEmpty, pairDisabledReason == nil,
      !items.isEmpty, Set(items.map(\.entry.path)).count == items.count, !destination.isEmpty
    else { return nil }
    self.items = items
    frozenDestination = destination
    frozenSource = provenance(source, path: source.root)
    frozenTarget = provenance(target, path: destination)
    frozenPolicy = policy
    start(capture: true)
    return batchID
  }
  public func retryFailed() {
    guard !running, !resetting, !retryable.isEmpty else { return }
    let paths = Set(retryable.map(\.source.path))
    results.removeAll { paths.contains($0.source.path) }
    start(only: paths)
  }
  public func uploadMore() async {
    guard !running, !resetting, !results.isEmpty else { return }
    resetting = true
    await resetSources()
    await source.refresh()
    batchID = UUID()
    fileIDs = [:]
    items = []
    folders = [:]
    createdFolders = []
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

  /// What one run of the batch does with one ticked item.
  private struct Work {
    let item: CopyItem
    /// Parents come before their subfolders.
    let folders: [String]
    let files: [UploadPickerEntry]
    var bytes: Int64 { files.reduce(0) { $0 + $1.size } }
  }

  /// One attempt covers a ticked item, with everything inside a folder.
  private struct Attempt {
    let id = UUID()
    let item: UploadPickerEntry
    let bytes: Int64
    let started = Date()
    /// The batch's bytes before this item.
    let base: Int64
    var counts: UploadPickerFolderCounts?
    var copiedBytes: Int64 = 0
    var result: SSHFileUploadResult?
    /// The first one in the item.
    var error: SSHFileUploadError?

    func folderResult(at path: String) -> SSHFileUploadResult {
      SSHFileUploadResult(
        outcome: .uploaded, basename: (path as NSString).lastPathComponent, path: path,
        bytes: copiedBytes)
    }
  }

  /// `only` limits a retry to those source paths, and to the folders they need.
  private func work(only: Set<String>?) -> [Work] {
    let needed = only.map { paths -> Set<String> in
      var needed: Set<String> = []
      for var path in paths {
        while needed.insert(path).inserted { path = Self.parent(path) }
      }
      return needed
    }
    return items.compactMap { item in
      guard needed?.contains(item.entry.path) ?? true else { return nil }
      return Work(
        item: item,
        folders: (item.contents?.folders ?? []).filter { needed?.contains($0) ?? true },
        files: (item.contents?.files ?? [item.entry]).filter { only?.contains($0.path) ?? true })
    }
  }

  private func start(only: Set<String>? = nil, capture: Bool = false) {
    guard let frozenSource, let frozenTarget else { return }
    let work = work(only: only)
    running = true
    cancelling = false
    stopped = false
    changed = false
    completedCount = 0
    completedBytes = 0
    transferred = 0
    batchCount = work.reduce(0) { $0 + $1.files.count }
    batchBytes = work.reduce(0) { $0 + $1.bytes }
    let uploadedDestination = frozenDestination
    let batch = batchID
    let started = Date()
    emit(.batchStarted, batch: batch, started: started)
    batchTask = Task {
      if capture {
        captureFailures = await prepare(
          frozenSource.endpoint, frozenTarget.endpoint, frozenDestination,
          items.filter { $0.contents == nil }.map(\.entry))
      }
      for item in work { await copyItem(item, batch: batch) }
      running = false
      cancelling = false
      finalizing = false
      emit(.batchEnded, batch: batch, started: started)
      if changed, target.endpoint == frozenTarget.endpoint {
        target.load(uploadedDestination)
      }
    }
  }

  private func copyItem(_ work: Work, batch: UUID) async {
    let entry = work.item.entry
    var attempt = Attempt(
      item: entry, bytes: work.bytes, base: completedBytes,
      counts: work.item.contents.map { UploadPickerFolderCounts(links: $0.links) })
    _ = fileID(entry.path)
    // A retry must not report a folder as copied while something in it still has an error.
    let left = results.filter {
      $0.error != nil
        && ($0.source.path == entry.path || $0.source.path.hasPrefix(entry.path + "/"))
    }
    attempt.error = left.first?.error
    attempt.counts?.failed = left.count
    currentName = entry.name
    emit(.attemptStarted, batch: batch, attempt: attempt, started: attempt.started)
    await createFolders(work.folders, attempt: &attempt)
    for file in work.files { await copyFile(file, batch: batch, attempt: &attempt) }
    var result = attempt.result
    if attempt.counts != nil {
      result = attempt.error == nil ? folders[entry.path].map(attempt.folderResult) : nil
    }
    emit(
      .outcome, batch: batch, attempt: attempt, bytes: completedBytes - attempt.base,
      result: result, error: attempt.error, started: attempt.started)
  }

  /// Creates what is still missing of a ticked folder.
  private func createFolders(_ paths: [String], attempt: inout Attempt) async {
    guard let endpoint = frozenTarget?.endpoint else { return }
    for path in paths where folders[path] == nil {
      let ticked = path == attempt.item.path
      let name = (path as NSString).lastPathComponent
      let source = UploadPickerEntry(path: path, name: name, isDirectory: true, size: 0)
      currentName = displayName(path, in: attempt)
      do {
        try checkRunning()
        guard let parent = ticked ? frozenDestination : folders[Self.parent(path)]
        else { throw SSHFileUploadError.notStarted }
        let folder: (path: String, created: Bool)
        if ticked && frozenPolicy == .keepBoth {
          folder = (try await createNumberedFolder(name, in: parent, on: endpoint), true)
        } else {
          folder = try await createMergedFolder(name, in: parent, on: endpoint)
        }
        folders[path] = folder.path
        changed = changed || folder.created
        guard ticked else { continue }
        let createdName = (folder.path as NSString).lastPathComponent
        if folder.created { createdFolders.append(createdName) }
        record(
          source,
          result: SSHFileUploadResult(
            outcome: .uploaded, basename: createdName, path: folder.path, bytes: 0),
          attempt: &attempt)
      } catch {
        record(source, error: normalized(error), attempt: &attempt)
      }
    }
  }

  private func createNumberedFolder(
    _ name: String, in parent: String, on endpoint: UploadPickerEndpoint
  ) async throws -> String {
    for number in 0..<10_000 {
      try Task.checkCancellation()
      let path = (parent as NSString).appendingPathComponent(
        number == 0 ? name : "\(name) (\(number))")
      do {
        try await create(endpoint, path)
        return path
      } catch SSHFileUploadError.folderExists, SSHFileUploadError.nameTaken {}
    }
    throw SSHFileUploadError.remote("collision_limit")
  }

  /// Uses a folder that is already there. Subfolders do so under every policy.
  private func createMergedFolder(
    _ name: String, in parent: String, on endpoint: UploadPickerEndpoint
  ) async throws -> (path: String, created: Bool) {
    let path = (parent as NSString).appendingPathComponent(name)
    do {
      try await create(endpoint, path)
      return (path, true)
    } catch SSHFileUploadError.folderExists {
      return (path, false)
    }
  }

  private func copyFile(_ file: UploadPickerEntry, batch: UUID, attempt: inout Attempt) async {
    let inFolder = attempt.counts != nil
    let current = attempt
    currentName = displayName(file.path, in: attempt)
    attemptTransferred = 0
    finalizing = false
    var result: SSHFileUploadResult?
    var failure: SSHFileUploadError?
    do {
      try checkRunning()
      guard let destination = inFolder ? folders[Self.parent(file.path)] : frozenDestination
      else { throw SSHFileUploadError.notStarted }
      if !inFolder, let error = captureFailures[file.path] { throw error }
      result = try await transfer(
        file, destination, inFolder, frozenPolicy,
        { [weak self] bytes in await self?.progress(bytes, batch: batch, attempt: current) },
        { [weak self] in await self?.markFinalizing(file, batch: batch, attempt: current) })
    } catch {
      failure = normalized(error)
    }
    completedCount += 1
    completedBytes += result?.bytes ?? attemptTransferred
    // A file in a ticked folder may have grown since the folder was scanned.
    transferred = min(completedBytes, batchBytes)
    record(file, result: result, error: failure, attempt: &attempt)
  }

  private func record(
    _ source: UploadPickerEntry, result: SSHFileUploadResult? = nil,
    error: SSHFileUploadError? = nil, attempt: inout Attempt
  ) {
    results.append(
      UploadPickerResult(
        id: fileID(source.path), source: source, name: displayName(source.path, in: attempt),
        attemptID: attempt.id, result: result, error: error))
    if let error {
      attempt.error = attempt.error ?? error
      attempt.counts?.failed += 1
      if error == .staleSession || error == .unconfirmed || error == .staleDestination {
        stopped = true
      }
    } else if let result, !source.isDirectory {
      attempt.result = result
      if result.outcome == .uploaded {
        changed = true
        attempt.counts?.copied += 1
        attempt.copiedBytes += result.bytes
      } else {
        attempt.counts?.skipped += 1
      }
    }
  }

  private func checkRunning() throws {
    try Task.checkCancellation()
    if stopped { throw SSHFileUploadError.notStarted }
  }
  private func normalized(_ error: Error) -> SSHFileUploadError {
    error as? SSHFileUploadError
      ?? (Task.isCancelled ? .cancelled : .remote(error.localizedDescription))
  }
  private func fileID(_ path: String) -> UUID {
    let id = fileIDs[path] ?? UUID()
    fileIDs[path] = id
    return id
  }
  private func displayName(_ path: String, in attempt: Attempt) -> String {
    attempt.item.name + path.dropFirst(attempt.item.path.count)
  }
  private static func parent(_ path: String) -> String {
    (path as NSString).deletingLastPathComponent
  }
  private func progress(_ bytes: Int64, batch: UUID, attempt: Attempt) {
    attemptTransferred = bytes
    transferred = min(completedBytes + bytes, batchBytes)
    emit(
      .progress, batch: batch, attempt: attempt, bytes: completedBytes - attempt.base + bytes,
      started: attempt.started)
  }
  private func markFinalizing(_ file: UploadPickerEntry, batch: UUID, attempt: Attempt) {
    attemptTransferred = file.size
    transferred = min(completedBytes + file.size, batchBytes)
    finalizing = true
    guard attempt.counts == nil else { return }
    emit(.finalizing, batch: batch, attempt: attempt, bytes: file.size, started: attempt.started)
  }
  private func emit(
    _ phase: UploadPickerObservation.Phase, batch: UUID, attempt: Attempt? = nil,
    bytes: Int64? = nil, result: SSHFileUploadResult? = nil, error: SSHFileUploadError? = nil,
    started: Date
  ) {
    let name = attempt.map { attempt in
      folders[attempt.item.path].map { ($0 as NSString).lastPathComponent } ?? attempt.item.name
    }
    observation?(
      UploadPickerObservation(
        phase: phase, pickerID: id, batchID: batch,
        fileID: attempt.flatMap { fileIDs[$0.item.path] }, attemptID: attempt?.id,
        session: frozenTarget?.endpoint.paneID ?? frozenSource?.endpoint.paneID,
        sessionLabel: (frozenTarget?.endpoint == .local ? frozenSource?.label : frozenTarget?.label)
          ?? "Destination",
        originWindowID: originWindowID, basename: result?.basename ?? name,
        expectedBytes: attempt?.bytes ?? batchBytes,
        bytesTransferred: bytes ?? result?.bytes ?? 0, batchTotalBytes: batchBytes,
        batchTransferredBytes: transferred, batchFileCount: batchCount,
        batchCompletedCount: completedCount,
        destination: frozenDestination, result: result, error: error,
        duration: Date().timeIntervalSince(started),
        sourceEndpoint: frozenSource.map {
          UploadPickerProvenance(
            endpoint: $0.endpoint, label: $0.label, profileID: $0.profileID,
            path: attempt?.item.path ?? $0.path)
        },
        destinationEndpoint: frozenTarget, folder: attempt?.counts))
  }
}
