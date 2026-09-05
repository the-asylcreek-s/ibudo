import Foundation
import IbudoAppShell
import IbudoCore
import IbudoDiagnostics

final class ComposerRuntimeTraceLines: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []

  var values: [String] {
    lock.withLock { lines }
  }

  func append(_ line: String) {
    lock.withLock { lines.append(line) }
  }

  func removeAll() {
    lock.withLock { lines.removeAll() }
  }
}

final class ComposerRuntimeLifecycleRecorder: AppLifecycleRecording {
  func record(_: LifecycleEvent) {}
}

enum RuntimeDraftMutation: String, CaseIterable {
  case body
  case addComment
  case updateComment
  case deleteComment
  case removeAllComments

  func applying(to draft: ComposerDraft) throws -> ComposerDraft {
    var result = draft
    switch self {
    case .body:
      result.bodyText = "new body"
    case .addComment:
      result.sourceComments.append(try Self.newComment())
    case .updateComment:
      result.sourceComments[0] = try result.sourceComments[0].updatingCommentText("updated")
    case .deleteComment, .removeAllComments:
      result.sourceComments.removeAll()
    }
    return result
  }

  static func newComment() throws -> ComposerSourceComment {
    try ComposerSourceComment(
      id: ComposerSourceCommentID("new-comment"),
      location: LocalFileLocation(path: "/repo/New.swift", rootPath: "/repo"),
      lineRange: ComposerSourceLineRange(startLine: 1, endLine: 1),
      selectedText: "new source",
      commentText: "new comment"
    )
  }
}
