import Foundation
import IbudoStorage
import os

/// Encodes and writes view-state files on one background queue, so the main actor only projects
/// the state. Writes for a file are coalesced: the newest state wins.
private final class SessionViewStateWriter: @unchecked Sendable {
  private static let queue = DispatchQueue(label: "com.ibudo.session-view-state", qos: .utility)
  private static let logger = Logger(subsystem: "com.ibudo.app", category: "SessionViewState")

  private let fileURL: URL
  private let lock = NSLock()
  private var pending: (state: SessionViewState, generation: Int, onFailure: @Sendable (Int) -> Void)?

  init(fileURL: URL) {
    self.fileURL = fileURL
  }

  func submit(
    _ state: SessionViewState, generation: Int, onFailure: @escaping @Sendable (Int) -> Void
  ) {
    lock.lock()
    let wasPending = pending != nil
    pending = (state, generation, onFailure)
    lock.unlock()
    guard !wasPending else { return }
    Self.queue.async { [self] in writePending() }
  }

  /// Returns once everything submitted before this call is on disk.
  func drain() {
    Self.queue.sync {}
  }

  /// Writes on the queue, after anything already submitted, and reports whether it succeeded.
  func writeNow(_ state: SessionViewState) -> Bool {
    Self.queue.sync { write(state) }
  }

  private func writePending() {
    lock.lock()
    let work = pending
    pending = nil
    lock.unlock()
    guard let work else { return }
    if !write(work.state) { work.onFailure(work.generation) }
  }

  private func write(_ state: SessionViewState) -> Bool {
    do {
      try FileManager.default.createDirectory(
        at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      try encoder.encode(state).write(to: fileURL, options: .atomic)
      return true
    } catch {
      Self.logger.warning("session_view_state_write_failed")
      return false
    }
  }
}

/// Stores the import marker and presentation for one server installation in the app's namespace.
@MainActor
final class SessionViewStateStore {
  /// A change waits this long for the next one before the state is projected and saved.
  static let saveDelay: TimeInterval = 0.35

  private let fileURL: URL
  private let writer: SessionViewStateWriter
  private var writeGeneration = 0
  private let logger = Logger(subsystem: "com.ibudo.app", category: "SessionViewState")
  private var state = SessionViewState()
  private var imported = false
  private var readLiveState: (@MainActor () throws -> SessionViewState)?
  private var scheduler: SessionPersistenceScheduling?
  private var pendingSave: SessionPersistenceScheduledWork?
  private var saveRevision = 0
  private var dirty = false
  private var paused = false

  var hasDurableImport: Bool {
    var isDirectory: ObjCBool = false
    return imported
      && FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory)
      && !isDirectory.boolValue
  }

  init(root: URL, serverID: String) {
    let key = serverID.utf8.map { String(format: "%02x", $0) }.joined()
    fileURL = root.appendingPathComponent("session-view-state", isDirectory: true)
      .appendingPathComponent("\(key).json", isDirectory: false)
    writer = SessionViewStateWriter(fileURL: fileURL)
  }

  func load(_ rows: SessionRowSnapshot) -> SessionRowSnapshot {
    if rows.windows.isEmpty && rows.workspaces.isEmpty && rows.workspaceTabs.isEmpty
      && rows.paneTabs.isEmpty && rows.layoutSnapshots.isEmpty
    {
      state = SessionViewState()
      imported = persist()
      return rows
    }
    if let saved = imported ? state : read() {
      do {
        let overlaid = try SessionViewStateRows.overlay(saved, on: rows)
        state = saved
        imported = true
        return overlaid
      } catch {
        logger.warning("session_view_state_overlay_failed")
      }
    }

    state = SessionViewStateRows.extract(rows)
    imported = persist()
    // The first restore still has the source values and their original recovery diagnostics.
    return rows
  }

  func bind(
    scheduler: SessionPersistenceScheduling,
    readLiveState: @escaping @MainActor () throws -> SessionViewState
  ) {
    self.scheduler = scheduler
    self.readLiveState = readLiveState
  }

  func markDirty() {
    // A change during a reset is saved when the reset resumes.
    dirty = true
    guard !paused, let scheduler else { return }
    cancelPendingSave()
    let revision = saveRevision
    pendingSave = scheduler.schedule(after: Self.saveDelay) { [weak self] in
      guard let self, saveRevision == revision else { return }
      pendingSave = nil
      projectAndSave()
    }
  }

  /// Projects the live state and returns once it is on disk. Quit and teardown paths call this;
  /// the debounce takes the background route instead.
  func flush() {
    projectAndSave()
    writer.drain()
  }

  @discardableResult
  private func projectAndSave() -> Bool {
    cancelPendingSave()
    guard dirty, !paused, let readLiveState else { return false }
    do {
      state = try readLiveState()
    } catch {
      logger.warning("session_view_state_projection_failed")
      return false
    }
    writeGeneration += 1
    writer.submit(state, generation: writeGeneration) { [weak self] generation in
      Task { @MainActor in
        guard let self, generation == self.writeGeneration else { return }
        self.dirty = true
      }
    }
    imported = true
    dirty = false
    if scheduler?.savesInBackground != true { writer.drain() }
    return true
  }

  func pauseForReset() {
    paused = true
    cancelPendingSave()
  }

  func resumeAfterReset() {
    paused = false
    if dirty { markDirty() }
  }

  func clearAfterReset() {
    cancelPendingSave()
    dirty = false
    state = SessionViewState()
    imported = persist()
  }

  func retire() {
    cancelPendingSave()
    readLiveState = nil
    scheduler = nil
    dirty = false
  }

  private func cancelPendingSave() {
    saveRevision += 1
    pendingSave?.cancel()
    pendingSave = nil
  }

  private func read() -> SessionViewState? {
    do {
      let saved = try JSONDecoder().decode(SessionViewState.self, from: Data(contentsOf: fileURL))
      guard saved.version == 1 else { throw CocoaError(.coderReadCorrupt) }
      return saved
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      logger.warning("session_view_state_read_failed")
      return nil
    }
  }

  private func persist() -> Bool {
    writer.writeNow(state)
  }
}
