import Foundation
import IbudoStorage
import os

/// Stores the import marker and presentation for one server installation in the app's namespace.
@MainActor
final class SessionViewStateStore {
  private let fileURL: URL
  private let logger = Logger(subsystem: "com.ibudo.app", category: "SessionViewState")
  private var state = SessionViewState()
  private var imported = false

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
        logger.warning("Could not restore local session view state: \(error)")
      }
    }

    state = SessionViewStateRows.extract(rows)
    imported = persist()
    // The first restore still has the source values and their original recovery diagnostics.
    return rows
  }

  func capture(_ rows: SessionRowSnapshot) {
    guard imported else { return }
    state = SessionViewStateRows.extract(rows)
    _ = persist()
  }

  func clearAfterReset() {
    state = SessionViewState()
    persist()
  }

  private func read() -> SessionViewState? {
    do {
      let saved = try JSONDecoder().decode(SessionViewState.self, from: Data(contentsOf: fileURL))
      guard saved.version == 1 else { throw CocoaError(.coderReadCorrupt) }
      return saved
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      logger.warning("Could not read local session view state: \(error)")
      return nil
    }
  }

  @discardableResult
  private func persist() -> Bool {
    do {
      try FileManager.default.createDirectory(
        at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      try encoder.encode(state).write(to: fileURL, options: .atomic)
      return true
    } catch {
      logger.warning("Could not save local session view state: \(error)")
      return false
    }
  }
}
