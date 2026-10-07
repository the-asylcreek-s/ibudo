import Foundation
import IbudoCore

/// The bounded, immutable source snapshot shared by local and remote Neovim transports.
public struct NvimAddCommentRequest: Equatable, Sendable {
  public static let commentTextUTF8ByteLimit = 8_192
  public static let selectedTextUTF8ByteLimit = ComposerSourceComment.selectedTextUTF8ByteLimit + 4

  public let id: ComposerSourceCommentID
  public let path: String
  public let lineRange: ComposerSourceLineRange
  public let selectedText: String
  public let commentText: String

  public init(payload: [String: ActionPayload]) throws {
    guard case .string(let id) = payload["comment_id"], !id.isEmpty,
      id.utf8.count <= 128, !id.contains("\0"),
      case .string(let path) = payload["path"], !path.isEmpty,
      case .number(let start) = payload["start_line"],
      case .number(let end) = payload["end_line"],
      let startLine = Int(exactly: start), let endLine = Int(exactly: end),
      case .string(let selectedText) = payload["selected_text"],
      selectedText.utf8.count <= Self.selectedTextUTF8ByteLimit,
      case .string(let commentText) = payload["comment_text"],
      commentText.utf8.count <= Self.commentTextUTF8ByteLimit,
      !commentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { throw NvimCommentPayloadError.invalidPayload }
    self.id = ComposerSourceCommentID(id)
    self.path = path
    self.lineRange = try ComposerSourceLineRange(startLine: startLine, endLine: endLine)
    self.selectedText = selectedText
    self.commentText = commentText
  }
}

public enum NvimCommentPayloadError: Error {
  case invalidPayload
}

extension NvimActionHandlers {
  static func commentDescriptor(actions: NvimActionHandlers) -> ActionDescriptor {
    ActionDescriptor(
      id: "tool.nvim.add_comment", title: "Add Source Comment from nvim",
      category: .terminal, context: .terminalPane,
      payloadSchema: ActionPayloadSchema(fields: [
        "comment_id": ActionPayloadField(.string),
        "path": ActionPayloadField(.string),
        "start_line": ActionPayloadField(.number),
        "end_line": ActionPayloadField(.number),
        "selected_text": ActionPayloadField(.string),
        "comment_text": ActionPayloadField(.string),
      ]),
      sideEffects: [.mutatesSession], requiresConfirmation: false, recordsActivity: false,
      availability: actions.openFileInIbudoAvailability,
      handler: { request, context, _ in
        do {
          return actions.addComment(try NvimAddCommentRequest(payload: request.payload), context)
        } catch {
          let message = "Nvim source comment payload is invalid."
          return .failed(ActionDispatchFailure(message: message, diagnostic: ActionDispatchDiagnostic(
            actionID: request.id, domain: .terminal, severity: .error, recovery: .needsUserAction,
            message: message, diagnosticCode: "invalid_nvim_comment"
          )))
        }
      }
    )
  }
}
