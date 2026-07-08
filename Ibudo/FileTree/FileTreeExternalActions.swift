import AppKit
import Foundation
import IbudoCommands
import IbudoCore

@MainActor
struct FileTreeExternalActions {
  private let copyToPasteboard: (String) -> Bool
  private let revealInFinder: (URL) -> Bool
  private let openExternally: (URL) -> Bool

  init(
    copyToPasteboard: @escaping (String) -> Bool = { value in
      NSPasteboard.general.clearContents()
      return NSPasteboard.general.setString(value, forType: .string)
    },
    revealInFinder: @escaping (URL) -> Bool = { url in
      NSWorkspace.shared.activateFileViewerSelecting([url])
      return true
    },
    openExternally: @escaping (URL) -> Bool = { url in
      NSWorkspace.shared.open(url)
    }
  ) {
    self.copyToPasteboard = copyToPasteboard
    self.revealInFinder = revealInFinder
    self.openExternally = openExternally
  }

  func copy(_ value: String, actionID: ActionID) -> FileTreeActionResult {
    guard copyToPasteboard(value) else {
      return failed(actionID, "File tree path could not be copied.", "file_tree_copy_failed")
    }
    return .succeeded
  }

  func reveal(_ path: String, actionID: ActionID) -> FileTreeActionResult {
    guard revealInFinder(URL(fileURLWithPath: path)) else {
      return failed(actionID, "File tree path could not be revealed.", "file_tree_reveal_failed")
    }
    return .succeeded
  }

  func open(_ path: String, actionID: ActionID) -> FileTreeActionResult {
    guard openExternally(URL(fileURLWithPath: path)) else {
      return failed(actionID, "File tree path could not be opened.", "file_tree_open_failed")
    }
    return .succeeded
  }

  private func failed(
    _ actionID: ActionID,
    _ message: String,
    _ diagnosticCode: String
  ) -> FileTreeActionResult {
    .failed(FileTreeActionHandlers.failure(actionID, message, diagnosticCode))
  }
}
