import Foundation
import IbudoCore
import Observation

/// What one run of the batch does with one ticked item.
private struct Work {
  let item: UploadPickerEntry
  /// Parents come before their subfolders.
  let folders: [String]
  let files: [UploadPickerEntry]
  let bytes: Int64
  /// Nil for a file.
  let links: Int?
}

/// One attempt covers a ticked item, with everything inside a folder.
@MainActor
private final class Attempt {
  let id = UUID()
  let work: Work
  let started = Date()
  var unfinishedFiles: Int
  /// The bytes of the item's finished files.
  var completedBytes: Int64 = 0
  var item: UploadPickerEntry { work.item }

  init(_ work: Work) {
    self.work = work
    unfinishedFiles = work.files.count
  }
}

private struct Copying {
  let path: String
  let name: String
  let attemptID: UUID
  var bytes: Int64 = 0
  var finalizing = false
}

@MainActor @Observable
public final class UploadPickerModel {
  public let id = UUID()
  public let endpoints: CopyPickerEndpoints
  public var launchDestinationFolder: String?
  public let source: UploadPickerBrowser
  public let target: UploadPickerBrowser
  public let ticks: UploadPickerTicks
  public var collisionPolicy: SSHFileUploadCollisionPolicy = .keepBoth
  public private(set) var running = false
  public private(set) var cancelling = false
  public private(set) var results: [UploadPickerResult] = []
  public private(set) var completedCount = 0
  public private(set) var batchCount = 0
  public private(set) var batchBytes: Int64 = 0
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
  private var batchTask: Task<Void, Never>?
  private var fileIDs: [String: UUID] = [:]
  private var frozenDestination = ""
  private var frozenSource: UploadPickerProvenance?
  private var frozenTarget: UploadPickerProvenance?
  private var frozenPolicy = SSHFileUploadCollisionPolicy.keepBoth
  private var captureFailures: [String: SSHFileUploadError] = [:]
  private var items: [CopyItem] = []
  /// Where each source folder of the batch went. A retry copies into these and creates only the rest.
  private var folders: [String: String] = [:]
  private var completedBytes: Int64 = 0
  /// The files being copied, the one that started first in front.
  private var copying: [Copying] = []
  /// The item or folder started last, shown while no file is being copied.
  private var startedName = ""
  /// Each upload opens an SSH session, and sshd allows ten on a connection by default.
  private static let concurrentCopies = 4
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
    ticks = UploadPickerTicks(source: source, list: { try await list(.source, $0, $1) })
  }

  public var currentName: String { copying.first?.name ?? startedName }
  public var finalizing: Bool { copying.first?.finalizing ?? false }
  public var transferred: Int64 {
    // A file in a ticked folder may have grown since the folder was scanned.
    min(completedBytes + copying.reduce(0) { $0 + $1.bytes }, batchBytes)
  }
  public var skippedLinks: Int { items.reduce(0) { $0 + ($1.contents?.links ?? 0) } }
  public var direction: String { label(source.endpoint) + " → " + label(target.endpoint) }
  public var pairDisabledReason: String? {
    endpoints.disabledReason(source: source.endpoint, destination: target.endpoint)
  }
  public var foldersDisabledReason: String? {
    guard ticks.selection.ticked.values.contains(where: \.isDirectory) else { return nil }
    return endpoints[target.endpoint]?.foldersDisabledReason
  }
  public var canUpload: Bool {
    !running && !resetting && results.isEmpty && !ticks.items.isEmpty && pairDisabledReason == nil
      && foldersDisabledReason == nil && source.error == nil && target.error == nil
      && !target.folder.isEmpty
      && target.children[target.folder] != nil && target.errors[target.folder] == nil
      && target.newFolder == nil
  }
  public var retryable: [UploadPickerResult] {
    // A retry reuses the batch's pinned session and destination, which a stale result shows is gone.
    guard !results.contains(where: { $0.error == .staleDestination || $0.error == .staleSession })
    else { return [] }
    let unprepared = Set(
      results.filter { captureFailures[$0.source.path] != nil }.map(\.attemptID))
    return results.filter { $0.canRetry && !unprepared.contains($0.attemptID) }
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
    ticks.clear()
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
  /// A click on a row's checkbox or on a file's row. A shift-click ranges over `visible`.
  public func toggle(
    _ entry: UploadPickerEntry, visible: [UploadPickerEntry] = [], shift: Bool = false
  ) {
    guard !running && !resetting && results.isEmpty else { return }
    ticks.toggle(entry, visible: visible, shift: shift)
  }
  public func untick(_ path: String) {
    guard !running && !resetting && results.isEmpty else { return }
    ticks.untick(path)
  }

  public func upload() {
    guard canUpload else { return }
    _ = startTransfer(items: ticks.items, destination: target.folder, policy: collisionPolicy)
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
    ticks.clear()
    results = []
    captureFailures = [:]
    revealedAttemptID = nil
    startedName = ""
    completedBytes = 0
    completedCount = 0
    batchCount = 0
    batchBytes = 0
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
      let files = (item.contents?.files ?? [item.entry]).filter { only?.contains($0.path) ?? true }
      return Work(
        item: item.entry,
        folders: (item.contents?.folders ?? []).filter { needed?.contains($0) ?? true },
        files: files, bytes: files.reduce(0) { $0 + $1.size }, links: item.contents?.links)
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
          items.map(\.entry))
      }
      await copyItems(work, batch: batch)
      running = false
      cancelling = false
      emit(.batchEnded, batch: batch, started: started)
      if changed, target.endpoint == frozenTarget.endpoint {
        // A merged folder changes what the folders below the destination hold.
        let inside = uploadedDestination == "/" ? "/" : uploadedDestination + "/"
        for path in target.expanded where path.hasPrefix(inside) { target.load(path) }
        target.load(uploadedDestination)
      }
    }
  }

  /// Items start in order, each once a copy slot is free.
  private func copyItems(_ work: [Work], batch: UUID) async {
    await withTaskGroup(of: Void.self) { group in
      var usedSlots = 0
      for item in work {
        if usedSlots == Self.concurrentCopies {
          await group.next()
          usedSlots -= 1
        }
        let attempt = Attempt(item)
        startedName = attempt.item.name
        emit(.attemptStarted, batch: batch, attempt: attempt, started: attempt.started)
        await createFolders(item.folders, attempt: attempt)
        if item.files.isEmpty { finish(attempt, batch: batch) }
        for file in item.files {
          if usedSlots == Self.concurrentCopies {
            await group.next()
            usedSlots -= 1
          }
          usedSlots += 1
          // On the main actor from the start, so files start in the order they are added.
          let copy: @MainActor @Sendable () async -> Void = {
            await self.copyFile(file, batch: batch, attempt: attempt)
          }
          group.addTask(operation: copy)
        }
      }
    }
  }

  private func finish(_ attempt: Attempt, batch: UUID) {
    let item = attempt.item
    // A retry must not report a folder as copied while something in it still has an older error.
    let rows = results.filter {
      $0.attemptID == attempt.id || $0.error != nil && $0.source.path.hasPrefix(item.path + "/")
    }
    let errors = rows.compactMap(\.error)
    // What stopped the batch can end after the files it kept from starting.
    let error =
      errors.first { $0 == .unconfirmed } ?? errors.first { $0 != .notStarted } ?? errors.first
    var result = rows.last?.result
    if item.isDirectory {
      result = nil
      if error == nil, let path = folders[item.path] {
        result = SSHFileUploadResult(
          outcome: .uploaded, basename: (path as NSString).lastPathComponent, path: path,
          bytes: rows.reduce(0) { $0 + ($1.result?.bytes ?? 0) })
      }
    }
    emit(
      .outcome, batch: batch, attempt: attempt, bytes: attempt.completedBytes,
      result: result, error: error, rows: rows, started: attempt.started)
  }

  /// Creates what is still missing of a ticked folder.
  private func createFolders(_ paths: [String], attempt: Attempt) async {
    guard let endpoint = frozenTarget?.endpoint else { return }
    for path in paths where folders[path] == nil {
      let ticked = path == attempt.item.path
      let name = (path as NSString).lastPathComponent
      let source = UploadPickerEntry(path: path, name: name, isDirectory: true, size: 0)
      startedName = displayName(path, in: attempt)
      do {
        try checkRunning()
        if ticked, let error = captureFailures[path] { throw error }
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
          attempt: attempt)
      } catch {
        record(source, error: normalized(error), attempt: attempt)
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

  private func copyFile(_ file: UploadPickerEntry, batch: UUID, attempt: Attempt) async {
    let inFolder = attempt.item.isDirectory
    copying.append(
      Copying(path: file.path, name: displayName(file.path, in: attempt), attemptID: attempt.id))
    var result: SSHFileUploadResult?
    var failure: SSHFileUploadError?
    do {
      try checkRunning()
      guard let destination = inFolder ? folders[Self.parent(file.path)] : frozenDestination
      else { throw SSHFileUploadError.notStarted }
      if !inFolder, let error = captureFailures[file.path] { throw error }
      result = try await transfer(
        file, destination, inFolder, frozenPolicy,
        { [weak self] bytes in
          await self?.progress(file, bytes: bytes, batch: batch, attempt: attempt)
        },
        { [weak self] in await self?.markFinalizing(file, batch: batch, attempt: attempt) })
    } catch {
      failure = normalized(error)
    }
    let bytes = result?.bytes ?? copying.first { $0.path == file.path }?.bytes ?? 0
    copying.removeAll { $0.path == file.path }
    completedCount += 1
    completedBytes += bytes
    attempt.completedBytes += bytes
    record(file, result: result, error: failure, attempt: attempt)
    attempt.unfinishedFiles -= 1
    if attempt.unfinishedFiles == 0 { finish(attempt, batch: batch) }
  }

  private func record(
    _ source: UploadPickerEntry, result: SSHFileUploadResult? = nil,
    error: SSHFileUploadError? = nil, attempt: Attempt
  ) {
    results.append(
      UploadPickerResult(
        id: fileID(source.path), source: source, name: displayName(source.path, in: attempt),
        attemptID: attempt.id, result: result, error: error))
    if error == .staleSession || error == .unconfirmed || error == .staleDestination {
      stopped = true
    }
    if !source.isDirectory, result?.outcome == .uploaded { changed = true }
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
  private func progress(
    _ file: UploadPickerEntry, bytes: Int64, batch: UUID, attempt: Attempt
  ) {
    guard let index = copying.firstIndex(where: { $0.path == file.path }) else { return }
    copying[index].bytes = bytes
    emit(
      .progress, batch: batch, attempt: attempt, bytes: copiedBytes(attempt),
      started: attempt.started)
  }
  private func markFinalizing(_ file: UploadPickerEntry, batch: UUID, attempt: Attempt) {
    guard let index = copying.firstIndex(where: { $0.path == file.path }) else { return }
    copying[index].bytes = max(copying[index].bytes, file.size)
    copying[index].finalizing = true
    guard !attempt.item.isDirectory else { return }
    emit(.finalizing, batch: batch, attempt: attempt, bytes: file.size, started: attempt.started)
  }
  private func copiedBytes(_ attempt: Attempt) -> Int64 {
    copying.reduce(attempt.completedBytes) { $0 + ($1.attemptID == attempt.id ? $1.bytes : 0) }
  }
  private func emit(
    _ phase: UploadPickerObservation.Phase, batch: UUID, attempt: Attempt? = nil,
    bytes: Int64? = nil, result: SSHFileUploadResult? = nil, error: SSHFileUploadError? = nil,
    rows: [UploadPickerResult] = [], started: Date
  ) {
    let name = attempt.map { attempt in
      folders[attempt.item.path].map { ($0 as NSString).lastPathComponent } ?? attempt.item.name
    }
    observation?(
      UploadPickerObservation(
        phase: phase, pickerID: id, batchID: batch,
        fileID: attempt.map { fileID($0.item.path) }, attemptID: attempt?.id,
        session: frozenTarget?.endpoint.paneID ?? frozenSource?.endpoint.paneID,
        sessionLabel: (frozenTarget?.endpoint == .local ? frozenSource?.label : frozenTarget?.label)
          ?? "Destination",
        originWindowID: originWindowID, basename: result?.basename ?? name,
        expectedBytes: attempt?.work.bytes ?? batchBytes,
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
        destinationEndpoint: frozenTarget,
        folder: attempt?.work.links.map { UploadPickerCounts(rows, links: $0) }))
  }
}
