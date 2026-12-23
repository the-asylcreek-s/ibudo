import AppKit
import Darwin
import Foundation
import IbudoCore
import XCTest
import os

@testable import IbudoTerminalRuntime

func jsonObject(_ data: Data) throws -> [String: Any] {
  try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

func serviceResponse(
  _ call: [String: Any], owner: ServerIdentity, result: [String: Any], revision: UInt64 = 1
) throws -> Data {
  try serviceResponse(call, owner: owner, rawResult: result, revision: revision)
}

/// A result that is not an object, such as the page of an index.
func serviceResponse(
  _ call: [String: Any], owner: ServerIdentity, rawResult result: Any, revision: UInt64 = 1
) throws -> Data {
  try JSONSerialization.data(withJSONObject: [
    "type": "service",
    "service": [
      "id": XCTUnwrap(call["id"] as? String), "version": 1, "revision": revision,
      "identity": ["serverID": owner.serverID, "epoch": owner.epoch], "result": result,
    ] as [String: Any],
  ])
}

/// The production stream must send hello before attach. The fixture never starts a terminal or SSH.
final class TerminalAttachFixture: Sendable {
  private struct Cues {
    var attachFrames: [Data] = []
    var operations: [String] = []
    var input: [String: Data] = [:]
    var detaches = 0
    var sizeClaims = 0
  }
  private let cues = OSAllocatedUnfairLock(initialState: Cues())
  enum PasteReply: Sendable { case acknowledge, disconnect }
  private let pasteReply = OSAllocatedUnfairLock<PasteReply?>(initialState: nil)
  private let pasteReplyReady = DispatchSemaphore(value: 0)
  private let holdPasteReplies: Bool
  private let listener: DispatchSourceRead
  let path: String
  let owner: ServerIdentity
  let capturesInput: Bool
  var attaches: [[String: Any]] {
    cues.withLock { $0.attachFrames }.compactMap { try? jsonObject($0) }
  }
  var operations: [String] { cues.withLock { $0.operations } }
  var detaches: Int { cues.withLock { $0.detaches } }
  var sizeClaims: Int { cues.withLock { $0.sizeClaims } }

  func input(for terminalID: String) -> String {
    cues.withLock { String(decoding: $0.input[terminalID] ?? Data(), as: UTF8.self) }
  }

  func finishPaste(_ reply: PasteReply) {
    pasteReply.withLock { $0 = reply }
    pasteReplyReady.signal()
  }

  init(owner: ServerIdentity, capturesInput: Bool = false, holdPasteReplies: Bool = false) throws {
    self.capturesInput = capturesInput
    self.holdPasteReplies = holdPasteReplies
    let path = "/tmp/ibudo-pane-\(UUID().uuidString).sock"
    self.path = path
    self.owner = owner
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let length = socklen_t(address.sun_len)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8) + [0]) }
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, length)
      }
    }
    guard bound == 0, Darwin.listen(fd, 16) == 0 else {
      Darwin.close(fd)
      throw POSIXError(.EIO)
    }
    listener = DispatchSource.makeReadSource(fileDescriptor: fd)
    listener.setEventHandler { [weak self] in
      let connection = Darwin.accept(fd, nil, nil)
      guard connection >= 0 else { return }
      DispatchQueue.global().async {
        defer { Darwin.close(connection) }
        try? self?.serve(connection)
      }
    }
    listener.setCancelHandler { [path] in
      Darwin.close(fd)
      Darwin.unlink(path)
    }
    listener.activate()
  }

  deinit { listener.cancel() }

  private func serve(_ fd: Int32) throws {
    var timeout = timeval(tv_sec: 3, tv_usec: 0)
    var noSignal: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
    var verified = false
    var attached = false
    var terminalID: String?
    defer { if attached { cues.withLock { $0.detaches += 1 } } }
    while let line = readLine(fd) {
      let frame = try jsonObject(line)
      if let call = frame["service"] as? [String: Any] {
        if call["method"] as? String == "session.subscribe" { return }
        XCTAssertEqual(call["method"] as? String, "server.info")
        var info = OwnerPaneService.info()
        info["inputAcknowledgements"] = capturesInput
        try send(serviceResponse(call, owner: owner, result: info), to: fd)
        return
      }
      let op = try XCTUnwrap(frame["op"] as? String)
      cues.withLock { $0.operations.append(op) }
      switch op {
      case "hello":
        verified = true
        try send(
          JSONSerialization.data(withJSONObject: [
            "type": "hello", "serverID": owner.epoch, "protocolVersion": 3,
          ]), to: fd)
      case "list":
        try send(Data(#"{"type":"list"}"#.utf8), to: fd)
        return
      case "attach":
        XCTAssertTrue(verified)
        attached = true
        cues.withLock { $0.attachFrames.append(line) }
        terminalID = frame["terminalID"] as? String
        if capturesInput {
          try send(Data(#"{"type":"snapshot","data":"","inputAcknowledgements":true}"#.utf8), to: fd)
        }
      case "resize":
        if frame["claim"] as? Bool == true { cues.withLock { $0.sizeClaims += 1 } }
      case "input":
        if let terminalID, let payload = frame["data"] as? String, let bytes = Data(base64Encoded: payload) {
          cues.withLock { $0.input[terminalID, default: Data()].append(bytes) }
        }
        if let id = frame["inputID"] as? String {
          if holdPasteReplies {
            guard pasteReplyReady.wait(timeout: .now() + 15) == .success,
              pasteReply.withLock({ $0 }) == .acknowledge
            else { return }
          }
          try send(JSONSerialization.data(withJSONObject: ["type": "inputAck", "inputID": id]), to: fd)
        }
      default: break
      }
    }
  }

  private func readLine(_ fd: Int32) -> Data? {
    var line = Data()
    var byte: UInt8 = 0
    while Darwin.read(fd, &byte, 1) == 1 {
      if byte == 10 { return line }
      line.append(byte)
    }
    return nil
  }

  private func send(_ line: Data, to fd: Int32) throws {
    let frame = line + Data([10])
    let written = frame.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
    guard written == frame.count else { throw POSIXError(.EIO) }
  }
}

@MainActor
final class ClipboardTestDrag: NSObject, NSDraggingInfo {
  let draggingPasteboard = NSPasteboard.withUniqueName()
  var draggingDestinationWindow: NSWindow? { nil }
  var draggingSourceOperationMask: NSDragOperation { .copy }
  var draggingLocation: NSPoint { .zero }
  var draggedImageLocation: NSPoint { .zero }
  nonisolated var draggedImage: NSImage? { nil }
  var draggingSource: Any? { nil }
  var draggingSequenceNumber: Int { 0 }
  var draggingFormation: NSDraggingFormation = .none
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 0
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }

  func slideDraggedImage(to screenPoint: NSPoint) {}
  func resetSpringLoading() {}
  func enumerateDraggingItems(
    options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
    searchOptions: [NSPasteboard.ReadingOptionKey: Any],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
}
