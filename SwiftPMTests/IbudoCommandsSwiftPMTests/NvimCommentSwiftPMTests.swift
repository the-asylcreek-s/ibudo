import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct NvimCommentSwiftPMTests {
  static var payload: [String: ActionPayload] {
    ["comment_id": .string("comment-1"), "path": .string("/repo/file.swift"),
     "start_line": .number(2), "end_line": .number(4),
     "selected_text": .string("two\nthree\nfour"), "comment_text": .string("explain")]
  }

  @Test func validatesRangeTypesAndUTF8Bounds() throws {
    #expect(try NvimAddCommentRequest(payload: Self.payload).lineRange.endLine == 4)
    for (key, value): (String, ActionPayload) in [
      ("start_line", .number(0)), ("end_line", .number(1)),
      ("start_line", .number(1.5)), ("end_line", .number(.infinity)),
      ("comment_id", .string("")), ("comment_text", .string(" \n")),
      ("comment_text", .string(String(repeating: "😀", count: 2049))),
      ("selected_text", .string(String(repeating: "a", count: 65541))),
    ] {
      var payload = Self.payload
      payload[key] = value
      #expect(throws: (any Error).self) { try NvimAddCommentRequest(payload: payload) }
    }
    var payload = Self.payload
    payload["selected_text"] = .string(String(repeating: "a", count: 65535) + "😀")
    let request = try NvimAddCommentRequest(payload: payload)
    let comment = try ComposerSourceComment(id: request.id,
      location: LocalFileLocation(path: request.path), lineRange: request.lineRange,
      selectedText: request.selectedText, commentText: request.commentText)
    #expect(comment.selectedTextWasTruncated)
    #expect(comment.selectedText.utf8.count == 65535)
  }

  @Test func onlyCommentFieldsAcceptLargerWireStrings() throws {
    func decode(action: String, field: String, text: String, tool: String = "nvim", instance: String? = "nvim-1") throws {
      var source = ["kind": "helper", "tool": tool]
      source["instance_id"] = instance
      let envelope: [String: Any] = [
        "protocol": "ibudo-control", "schema_version": 1, "request_id": "comment-wire",
        "source": source,
        "intent": ["kind": "action.run", "action_id": action, "payload": [field: text]],
      ]
      _ = try LocalControlRequest.decode(from: JSONSerialization.data(withJSONObject: envelope))
    }
    try decode(action: "tool.nvim.add_comment", field: "selected_text", text: String(repeating: "a", count: 65540))
    try decode(action: "tool.nvim.add_comment", field: "comment_text", text: String(repeating: "a", count: 8192))
    #expect(throws: (any Error).self) {
      try decode(action: "tool.nvim.open_file", field: "path", text: String(repeating: "a", count: 4097))
    }
    #expect(throws: (any Error).self) {
      try decode(action: "tool.nvim.add_comment", field: "path", text: String(repeating: "a", count: 4097))
    }
    #expect(throws: (any Error).self) {
      try decode(action: "tool.nvim.add_comment", field: "comment_text", text: "valid", tool: "other")
    }
    #expect(throws: (any Error).self) {
      try decode(action: "tool.nvim.add_comment", field: "comment_text", text: "valid", instance: nil)
    }
  }
}
