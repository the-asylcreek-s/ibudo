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
    board.setData(try bitmap().representation(using: .tiff, properties: [:]), forType: .tiff)
    let change = board.changeCount
    let metadata = SSHImagePasteClipboardMetadata(offeredTypes: board.types!.map(\.rawValue),
      sourceType: NSPasteboard.PasteboardType.png.rawValue, conversion: .originalPNG)
    let captured = SSHImagePasteClipboard.capture(board)
    XCTAssertEqual(captured, .image(.init(bytes: bytes, metadata: metadata)))
    XCTAssertEqual(board.changeCount, change)
    board.clearContents()
    board.setString("later", forType: .string)
    XCTAssertEqual(captured, .image(.init(bytes: bytes, metadata: metadata)))
  }

  func testTextAndPlaintextFileURLsPassThroughAndMalformedImageIsRejectedWithoutMutation() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("text", forType: .string)
    XCTAssertEqual(SSHImagePasteClipboard.capture(board), .none)
    board.clearContents()
    board.setString("file:///tmp/private.png", forType: .string)
    XCTAssertEqual(SSHImagePasteClipboard.capture(board), .none)
    board.clearContents()
    board.setData(Data([1, 2]), forType: .tiff)
    let change = board.changeCount
    XCTAssertEqual(SSHImagePasteClipboard.capture(board), .unsupported(.init(
      offeredTypes: board.types!.map(\.rawValue), conversion: .unsupported)))
    XCTAssertEqual(board.changeCount, change)
    XCTAssertEqual(board.data(forType: .tiff), Data([1, 2]))
  }

  func testTextBeatsAnImageUnlessItIsThePicturesOwnAddress() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let bytes = Data([137, 80, 78, 71])
    board.setData(bytes, forType: .png)
    board.setString("caption", forType: .string)
    XCTAssertEqual(SSHImagePasteClipboard.capture(board), .none)
    board.clearContents()
    board.setData(bytes, forType: .png)
    board.setString("https://example.com/cat.png", forType: .URL)
    board.setString("https://example.com/cat.png", forType: .string)
    guard case .image = SSHImagePasteClipboard.capture(board) else {
      return XCTFail("The picture must win over its own address")
    }
  }

  func testUnreadableCopiedFileSaysWhenItCameFromAnotherMac() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    func capture(_ file: URL, fromAnotherMac: Bool) -> SSHImagePasteClipboard {
      let item = NSPasteboardItem()
      item.setString(file.absoluteString, forType: .fileURL)
      if fromAnotherMac { item.setData(Data(), forType: .init("com.apple.is-remote-clipboard")) }
      board.clearContents()
      XCTAssertTrue(board.writeObjects([item]))
      return SSHImagePasteClipboard.capture(board)
    }
    let missing = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    for (fromAnotherMac, expected) in [
      (true, "file_paste_sourceOnAnotherMac"), (false, "file_paste_sourceUnavailable"),
    ] {
      let captured = capture(missing, fromAnotherMac: fromAnotherMac)
      guard case .invalidFiles(_, let code) = captured else {
        return XCTFail("A missing file must be rejected")
      }
      XCTAssertEqual(code, expected)
    }
    XCTAssertEqual(
      SSHImagePasteTransfer.failureMessage("file_paste_sourceOnAnotherMac"),
      "This file was copied on another Mac, and macOS does not let ibùdó read it. "
        + "Save it on this Mac, then copy it again.")
    guard case .files = capture(URL(filePath: #filePath), fromAnotherMac: true) else {
      return XCTFail("A readable file must still be captured")
    }
  }

  func testTIFFConversionPreservesPixelDimensionsColorsAndAlpha() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let original = try bitmap()
    let tiff = try XCTUnwrap(original.representation(using: .tiff, properties: [:]))
    board.setData(tiff, forType: .tiff)
    let change = board.changeCount
    let offeredTypes = SSHImagePasteClipboardMetadata(offeredTypes: board.types!.map(\.rawValue),
      conversion: .convertedToPNG).offeredTypes
    guard case .image(let image) = SSHImagePasteClipboard.capture(board) else {
      return XCTFail("TIFF must be captured")
    }
    XCTAssertEqual(image.bytes, tiff)
    XCTAssertEqual(board.changeCount, change)
    XCTAssertEqual(board.data(forType: .tiff), tiff)
    XCTAssertNil(board.data(forType: .png))
    board.clearContents()
    board.setString("later", forType: .string)
    let data = try await image.pngData(isCurrent: { true })
    let decoded = try XCTUnwrap(NSBitmapImageRep(data: data))
    XCTAssertEqual(Array(data.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
    XCTAssertEqual(decoded.pixelsWide, 4)
    XCTAssertEqual(decoded.pixelsHigh, 2)
    XCTAssertTrue(decoded.hasAlpha)
    for x in 0..<4 {
      var actual = [Int](repeating: 0, count: 4)
      decoded.getPixel(&actual, atX: x, y: 0)
      XCTAssertEqual(actual, [x * 85, 128, 64, x == 0 ? 0 : x == 1 ? 128 : 255])
    }
    XCTAssertEqual(image.metadata.conversion, .convertedToPNG)
    XCTAssertEqual(image.metadata.offeredTypes, offeredTypes)
    XCTAssertEqual(image.metadata.sourceType, "public.tiff")
  }

  func testMalformedRepresentationDoesNotHideUsableJPEG() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setData(Data([1, 2]), forType: .tiff)
    let jpeg = try XCTUnwrap(bitmap().representation(using: .jpeg, properties: [:]))
    board.setData(jpeg, forType: .init("public.jpeg"))
    guard case .image(let image) = SSHImagePasteClipboard.capture(board) else {
      return XCTFail("JPEG must be captured")
    }
    let data = try await image.pngData(isCurrent: { true })
    let decoded = try XCTUnwrap(NSBitmapImageRep(data: data))
    XCTAssertEqual(decoded.pixelsWide, 4)
    XCTAssertEqual(decoded.pixelsHigh, 2)
    XCTAssertEqual(image.metadata.sourceType, "public.jpeg")
    XCTAssertEqual(image.metadata.conversion, .convertedToPNG)
  }

  func testConversionDiscardsPNGWhenThePaneBecomesStale() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setData(try bitmap().representation(using: .tiff, properties: [:]), forType: .tiff)
    guard case .image(let image) = SSHImagePasteClipboard.capture(board) else {
      return XCTFail("TIFF must be captured")
    }
    var checks = 0
    do {
      _ = try await image.pngData {
        checks += 1
        return checks == 1
      }
      XCTFail("Stale pane received converted PNG")
    } catch is CancellationError {
      XCTAssertEqual(checks, 2)
    }
  }

  private func bitmap() throws -> NSBitmapImageRep {
    let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 2,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .calibratedRGB, bitmapFormat: .alphaNonpremultiplied, bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = NSSize(width: 2, height: 1)
    for y in 0..<2 {
      for x in 0..<4 {
        var pixel = [x * 85, 128, 64, x == 0 ? 0 : x == 1 ? 128 : 255]
        bitmap.setPixel(&pixel, atX: x, y: y)
      }
    }
    return bitmap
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
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let view = IbudoGhosttyTerminalView(frame: .zero, paneContentID: "origin", adapter: adapter)
    let original = IbudoGhosttyTerminalView.hostKeyEquivalentPolicy
    defer { IbudoGhosttyTerminalView.hostKeyEquivalentPolicy = original }
    var panes: [PaneContentID] = []
    adapter.imagePasteHandler = { pane, _ in
      panes.append(pane)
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

  func testSSHPaneHandlesDroppedFilesAndImagesEvenWhenTheUploadCannotStart() {
    let adapter = GhosttyTerminalRuntimeAdapter(
      localServerSocketPath: unreachableLocalServerSocketPath)
    let view = IbudoGhosttyTerminalView(
      frame: .zero, paneContentID: "origin", adapter: adapter, isSSH: true)
    let drag = TerminalTestDrag()
    let board = drag.draggingPasteboard
    defer { board.releaseGlobally() }
    var handled: [NSPasteboard.Name] = []
    adapter.imagePasteHandler = { _, offered in
      handled.append(offered.name)
      return false
    }
    XCTAssertTrue(board.writeObjects([URL(filePath: #filePath) as NSURL]))
    XCTAssertEqual(view.draggingEntered(drag), .copy)
    XCTAssertTrue(view.performDragOperation(drag))
    board.clearContents()
    board.setData(Data([137, 80, 78, 71]), forType: .png)
    XCTAssertEqual(view.draggingUpdated(drag), .copy)
    XCTAssertTrue(view.performDragOperation(drag))
    XCTAssertEqual(handled, [board.name, board.name])
    board.clearContents()
    board.setString("text", forType: .string)
    _ = view.performDragOperation(drag)
    XCTAssertEqual(handled.count, 2)
  }

  func testRegistryEligibilityAndUnsupportedImageLifecycleAreSynchronous() throws {
    let adapter = RecordingManagedSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setData(Data([1]), forType: .tiff)
    XCTAssertFalse(registry.captureImagePaste(in: "missing", pasteboard: board))
    adapter.prepareResult = .running("pane")
    let request = managedSSHRequest(paneContentID: "pane")
    _ = registry.prepareManagedSSHTerminal(request)
    XCTAssertFalse(registry.captureImagePaste(in: "pane", pasteboard: board))
    let generation = SSHProcessGeneration(managed: request.resource)
    try registry.applyManagedSSH(
      "connected", for: request,
      helper: """
        ,"helper":{"generation":"helper","sessionID":"session","state":"ready",
        "capabilities":["control","filesystem.transport"]}
        """)
    var events: [SSHImagePasteEvent] = []
    registry.bindImagePasteObserver { events.append($0) }
    XCTAssertTrue(registry.captureImagePaste(in: "pane", pasteboard: board))
    XCTAssertEqual(events.map(\.phase), [.captured, .failed])
    XCTAssertEqual(events.last?.diagnosticCode, "image_paste_unsupported_image")
    XCTAssertEqual(events.last?.origin.processGeneration, generation)
    registry.endSSHProcessRemoteCapability(for: "pane")
  }
}

private final class TerminalTestDrag: NSObject, NSDraggingInfo {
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
