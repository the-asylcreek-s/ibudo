import AppKit
import GhosttyTerminal
import IbudoCore
@testable import IbudoTerminalRuntime
import XCTest

@MainActor
final class SSHImagePasteClipboardTests: XCTestCase {
  func testCapturePreservesPNGBytesAndClipboardAndSurvivesLaterChanges() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let bytes = Data([137, 80, 78, 71, 0, 255, 10, 13])
    board.setData(bytes, forType: .png)
    board.setString("original", forType: .string)
    let change = board.changeCount
    let captured = SSHImagePasteClipboard.capture(board)
    XCTAssertEqual(captured, .png(bytes))
    XCTAssertEqual(board.changeCount, change)
    XCTAssertEqual(board.string(forType: .string), "original")
    board.clearContents()
    board.setString("later", forType: .string)
    XCTAssertEqual(captured, .png(bytes))
  }

  func testTextPassesThroughAndUnsupportedImageIsRecognizedWithoutConversion() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("text", forType: .string)
    XCTAssertEqual(SSHImagePasteClipboard.capture(board), .none)
    board.clearContents()
    board.setData(Data([1, 2]), forType: .tiff)
    XCTAssertEqual(SSHImagePasteClipboard.capture(board), .unsupported)
  }

  func testOnlyExactCommandVPasteEventIsEligible() throws {
    for (modifiers, characters, expected) in [
      (NSEvent.ModifierFlags.command, "v", true),
      (.command.union(.capsLock), "V", true),
      (.command.union(.control), "v", false),
      (.control, "v", false), (.command.union(.shift), "v", false),
      (.command.union(.option), "v", false), (.command, "c", false),
    ] {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero,
          modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
          characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
          keyCode: 9))
      XCTAssertEqual(IbudoGhosttyTerminalView.isImagePasteKey(event), expected)
    }
  }

  func testViewRoutesMenuAndCommandPasteAndDefersHostKeys() throws {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let view = IbudoGhosttyTerminalView(frame: .zero, paneContentID: "origin", adapter: adapter)
    let original = IbudoGhosttyTerminalView.hostKeyEquivalentPolicy
    defer { IbudoGhosttyTerminalView.hostKeyEquivalentPolicy = original }
    var panes: [PaneContentID] = []
    adapter.imagePasteHandler = {
      panes.append($0)
      return true
    }
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero,
        modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
        characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9))
    IbudoGhosttyTerminalView.hostKeyEquivalentPolicy = .terminalFirst
    view.keyDown(with: event)
    view.paste(nil)
    XCTAssertEqual(panes, ["origin", "origin"])
    IbudoGhosttyTerminalView.hostKeyEquivalentPolicy = TerminalHostKeyEquivalentPolicy { _ in true }
    view.keyDown(with: event)
    XCTAssertEqual(panes.count, 2)
  }

  func testRegistryEligibilityAndUnsupportedImageLifecycleAreSynchronous() throws {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setData(Data([1]), forType: .tiff)
    XCTAssertFalse(registry.captureImagePaste(in: "missing", pasteboard: board))
    adapter.prepareResult = .running("pane")
    _ = registry.prepareSSHTerminal(sshLaunchRequest(paneContentID: "pane"))
    XCTAssertFalse(registry.captureImagePaste(in: "pane", pasteboard: board))
    let generation = try XCTUnwrap(adapter.sshPrepareRequests.last?.generation)
    adapter.reportProcessEvidence("pane", generation: generation, evidence: .execSucceeded)
    var events: [SSHImagePasteEvent] = []
    registry.bindImagePasteObserver { events.append($0) }
    XCTAssertTrue(registry.captureImagePaste(in: "pane", pasteboard: board))
    XCTAssertEqual(events.map(\.phase), [.captured, .failed])
    XCTAssertEqual(events.last?.diagnosticCode, "image_paste_unsupported_image")
    XCTAssertEqual(events.last?.origin.processGeneration, generation)
    registry.endSSHProcessRemoteCapability(for: "pane")
  }
}
