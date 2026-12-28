import Foundation
import IbudoAppShell
import IbudoCore

/// Only for what the user asked for. Scans ibùdó starts on its own stay quiet.
extension FileSearchRuntimeStore {
  func beginRebuildNotice(root: FileSearchRootIdentity, token: Int) {
    notices?.begin(
      indexNotice("Rebuilding the search index for \(folder(root))…", root: root, id: "\(token)"))
  }

  /// A nil code is success.
  func endRebuildNotice(_ operation: FileSearchRebuildOperation, failureCode: String?) {
    guard let notices, operation.actionID != nil else { return }
    var notice = indexNotice("", root: operation.root, id: "\(operation.token)")
    let outcome: BellOutcome
    switch failureCode {
    case nil:
      notice.title = "Rebuilt the search index for \(folder(operation.root))"
      outcome = .done
    case "file_search_rebuild_failed":
      notice.title = "Could not rebuild the search index for \(folder(operation.root))"
      notice.detail = "Check that the folder still exists and can be read."
      outcome = .failed
    default:
      return notices.drop(notice.id)
    }
    Task { [notice] in await notices.announce(notice, outcome) }
  }

  func announceIndexCleared(_ root: FileSearchRootIdentity) {
    guard let notices else { return }
    let notice = indexNotice(
      "Cleared the search index for \(folder(root))", root: root, id: "reset-\(UUID().uuidString)")
    Task { await notices.announce(notice, .done) }
  }

  /// The ID carries the rebuild's token: a cancelled rebuild reports after a newer one began.
  private func indexNotice(
    _ title: String, root: FileSearchRootIdentity, id: String
  ) -> BellNotice {
    BellNotice(
      id: "search-index-\(id)", subject: "search-index:\(root.rootPath)", title: title,
      place: folder(root), paneID: root.sourcePaneContentID)
  }

  private func folder(_ root: FileSearchRootIdentity) -> String {
    URL(fileURLWithPath: root.rootPath).lastPathComponent
  }
}
