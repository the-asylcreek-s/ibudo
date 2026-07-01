import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class FilePreviewPaneViewTests: XCTestCase {
  func testTextPreviewRendersLineNumbersAndTruncationState() throws {
    let content = FilePreviewTextContent(
      text: "first\nsecond",
      availability: .truncated(availableBytes: 12, totalBytes: 24)
    )
    let view = FilePreviewPaneView(
      request: try previewRequest(),
      state: .ready(.text(content)),
      dispatch: { _ in .succeeded(ActionDispatchReceipt(actionID: "unused")) }
    )

    XCTAssertEqual(content.lineNumbers, "1\n2")
    XCTAssertEqual(content.truncationMessage, "Showing 12 of 24 bytes")
    XCTAssertEqual(view.presentation, .text(title: "README.md", text: "first\nsecond"))
  }

  func testTextPreviewUsesNativeTextHost() {
    let text = (1...1_000).map { "line \($0)" }.joined(separator: "\n")
    let content = FilePreviewTextContent(text: text)

    let container = FilePreviewTextHost.makeContainer(content: content)
    let scrollView = container.scrollView
    let textView = scrollView.documentView as? NSTextView

    XCTAssertEqual(textView?.string, text)
    XCTAssertEqual(textView?.isEditable, false)
    XCTAssertEqual(textView?.isSelectable, true)
    XCTAssertEqual(textView?.isRichText, false)
    XCTAssertEqual(textView?.textContainer?.widthTracksTextView, false)
    XCTAssertFalse(scrollView.hasVerticalRuler)
    XCTAssertNil(scrollView.verticalRulerView)
    XCTAssertEqual(container.gutterView.lineCount, 1_000)
    XCTAssertEqual(textView?.textContainerInset.width, 10)
    XCTAssertTrue(container.gutterView.wantsLayer)
    XCTAssertEqual(container.gutterView.layer?.masksToBounds, true)
    XCTAssertGreaterThan(container.gutterView.gutterWidth, 30)
    XCTAssertEqual(scrollView.contentView.bounds.origin.x, 0, accuracy: 0.5)
    XCTAssertEqual(scrollView.contentView.bounds.origin.y, 0, accuracy: 0.5)
  }

  func testTextPreviewWrappedModeTracksViewportWidth() {
    let longLine = String(repeating: "wide ", count: 200)
    let content = FilePreviewTextContent(text: longLine)

    let container = FilePreviewTextHost.makeContainer(content: content, wrapsLines: true)
    let scrollView = container.scrollView
    let textView = scrollView.documentView as? NSTextView

    container.frame = NSRect(x: 0, y: 0, width: 320, height: 140)
    container.layoutSubtreeIfNeeded()

    XCTAssertEqual(scrollView.hasHorizontalScroller, false)
    XCTAssertEqual(textView?.isHorizontallyResizable, false)
    XCTAssertEqual(textView?.textContainer?.widthTracksTextView, true)
    XCTAssertGreaterThanOrEqual(textView?.frame.width ?? 0, scrollView.contentSize.width)
    XCTAssertEqual(textView?.frame.width ?? 0, scrollView.contentSize.width, accuracy: 0.5)
  }

  func testEmptyTextPreviewKeepsFirstLineNumberVisible() {
    let content = FilePreviewTextContent(text: "")
    let container = FilePreviewTextHost.makeContainer(content: content, wrapsLines: true)
    let scrollView = container.scrollView

    container.frame = NSRect(x: 0, y: 0, width: 320, height: 140)
    container.layoutSubtreeIfNeeded()

    XCTAssertEqual(container.gutterView.lineCount, 1)
    XCTAssertEqual(
      container.gutterView.visibleLineNumberRowsForTesting(in: scrollView.contentView.bounds),
      [1]
    )
  }

  func testWrappedContinuationRowsDoNotRepeatLogicalLineNumber() {
    let longLine = String(repeating: "wide ", count: 120)
    let content = FilePreviewTextContent(text: longLine)
    let container = FilePreviewTextHost.makeContainer(content: content, wrapsLines: true)
    let scrollView = container.scrollView

    container.frame = NSRect(x: 0, y: 0, width: 180, height: 220)
    container.layoutSubtreeIfNeeded()
    let rows = container.gutterView.visibleLineNumberRowsForTesting(
      in: scrollView.contentView.bounds)

    XCTAssertGreaterThan(rows.count, 1)
    XCTAssertEqual(rows.compactMap(\.self), [1])
    XCTAssertTrue(rows.dropFirst().allSatisfy { $0 == nil })
  }

  func testTextPreviewClearsHorizontalOffsetWhenWrappingTurnsOn() {
    let longLine = String(repeating: "wide ", count: 200)
    let content = FilePreviewTextContent(text: longLine)
    let container = FilePreviewTextHost.makeContainer(content: content)
    let scrollView = container.scrollView

    container.frame = NSRect(x: 0, y: 0, width: 320, height: 140)
    container.layoutSubtreeIfNeeded()
    scrollView.contentView.scroll(to: NSPoint(x: 220, y: 0))
    scrollView.reflectScrolledClipView(scrollView.contentView)

    XCTAssertGreaterThan(scrollView.contentView.bounds.origin.x, 0)

    FilePreviewTextHost.update(container, content: content, wrapsLines: true)

    XCTAssertEqual(scrollView.contentView.bounds.origin.x, 0, accuracy: 0.5)
  }

  func testLineNumbersUseVerticalVisibilityWhenTextScrollsHorizontally() {
    let longLine = String(repeating: "wide ", count: 300)
    let content = FilePreviewTextContent(
      text: [longLine, "short", "short", "short"].joined(separator: "\n"))
    let container = FilePreviewTextHost.makeContainer(content: content)
    let scrollView = container.scrollView

    container.frame = NSRect(x: 0, y: 0, width: 320, height: 140)
    container.layoutSubtreeIfNeeded()
    let visibleRect = scrollView.contentView.bounds
    let initialLineNumbers = container.gutterView.visibleLogicalLineNumbersForTesting(
      in: visibleRect)

    scrollView.contentView.scroll(to: NSPoint(x: 900, y: 0))
    scrollView.reflectScrolledClipView(scrollView.contentView)
    let shiftedLineNumbers = container.gutterView.visibleLogicalLineNumbersForTesting(
      in: visibleRect.offsetBy(dx: 100_000, dy: 0))

    XCTAssertGreaterThan(scrollView.contentView.bounds.origin.x, 0)
    XCTAssertEqual(shiftedLineNumbers, initialLineNumbers)
    XCTAssertTrue(shiftedLineNumbers.contains(2))
  }

  func testTextPreviewResizesDocumentViewWhenPaneResizes() {
    let content = FilePreviewTextContent(text: "short")
    let container = FilePreviewTextHost.makeContainer(content: content)
    let scrollView = container.scrollView
    let textView = scrollView.documentView as? NSTextView

    container.frame = NSRect(x: 0, y: 0, width: 240, height: 120)
    container.layoutSubtreeIfNeeded()
    let initialHeight = textView?.frame.height ?? 0

    container.frame = NSRect(x: 0, y: 0, width: 480, height: 320)
    container.layoutSubtreeIfNeeded()

    XCTAssertGreaterThan(textView?.frame.height ?? 0, initialHeight)
    XCTAssertGreaterThanOrEqual(textView?.frame.width ?? 0, scrollView.contentSize.width)
    XCTAssertGreaterThanOrEqual(textView?.frame.height ?? 0, scrollView.contentSize.height)
  }

  func testTextPreviewResetsScrollPositionWhenContentChanges() {
    let longLine = String(repeating: "wide ", count: 200)
    let longText = (1...200).map { "\($0) \(longLine)" }.joined(separator: "\n")
    let container = FilePreviewTextHost.makeContainer(
      content: FilePreviewTextContent(text: longText))
    let scrollView = container.scrollView

    container.frame = NSRect(x: 0, y: 0, width: 320, height: 140)
    container.layoutSubtreeIfNeeded()
    scrollView.contentView.scroll(to: NSPoint(x: 240, y: 360))
    scrollView.reflectScrolledClipView(scrollView.contentView)

    XCTAssertGreaterThan(scrollView.contentView.bounds.origin.x, 0)
    XCTAssertGreaterThan(scrollView.contentView.bounds.origin.y, 0)

    FilePreviewTextHost.update(container, content: FilePreviewTextContent(text: "short"))

    XCTAssertEqual(scrollView.contentView.bounds.origin.x, 0, accuracy: 0.5)
    XCTAssertEqual(scrollView.contentView.bounds.origin.y, 0, accuracy: 0.5)
  }

  func testTextPreviewKeepsGutterOutsideHorizontalScrollSpace() {
    let longLine = String(repeating: "wide ", count: 200)
    let content = FilePreviewTextContent(
      text: (1...20).map { "\($0) \(longLine)" }.joined(separator: "\n"))
    let container = FilePreviewTextHost.makeContainer(content: content)
    let scrollView = container.scrollView
    let textView = scrollView.documentView as? NSTextView

    container.frame = NSRect(x: 0, y: 0, width: 320, height: 140)
    container.layoutSubtreeIfNeeded()
    let initialGutterFrame = container.gutterView.frame

    scrollView.contentView.scroll(to: NSPoint(x: 220, y: 0))
    scrollView.reflectScrolledClipView(scrollView.contentView)

    XCTAssertEqual(container.gutterView.frame, initialGutterFrame)
    XCTAssertGreaterThanOrEqual(scrollView.frame.minX, container.gutterView.frame.maxX)
    XCTAssertEqual(textView?.frame.origin.x, 0)
    XCTAssertGreaterThan(scrollView.contentView.bounds.origin.x, 0)
  }

  func testImageViewportClipsZoomedDrawingToImageArea() throws {
    let view = VStack(spacing: 0) {
      Color.white
        .frame(width: 80, height: 24)
      FilePreviewImageViewport(size: CGSize(width: 80, height: 80)) {
        Color.red
          .frame(width: 80, height: 80)
          .scaleEffect(4)
          .offset(y: -70)
      }
    }
    .frame(width: 80, height: 104)

    let bitmap = try render(view: view, size: CGSize(width: 80, height: 104))

    XCTAssertTrue(isWhite(bitmap.colorAt(x: 40, yFromTop: 12)))
    XCTAssertTrue(isRed(bitmap.colorAt(x: 40, yFromTop: 91)))
  }

  func testExplicitMetadataStateKeepsPathActions() throws {
    var requests: [ActionRequest] = []
    let view = FilePreviewPaneView(
      request: try previewRequest(),
      state: .ready(.metadata(title: "Unsupported", message: "Binary file")),
      dispatch: { request in
        requests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )

    view.dispatch(.copyPath)
    view.dispatch(.openExternally)

    XCTAssertEqual(
      requests,
      [
        ActionRequest(id: "file_preview.copy_path", payload: ["pane_id": .string("pane-1")]),
        ActionRequest(id: "file_preview.open_externally", payload: ["pane_id": .string("pane-1")]),
      ]
    )
    XCTAssertEqual(
      view.presentation,
      .metadata(title: "Unsupported", message: "Binary file", path: "/workspace/README.md")
    )
  }

  func testNativeHostReleasesSessionOnDisappear() throws {
    let session = FilePreviewNativeSession(
      accepts: { _ in true },
      hostProvider: { _ in NSView() }
    )
    let view = FilePreviewNativeHost(
      state: FilePreviewNativeContent(
        url: URL(fileURLWithPath: "/workspace/README.pdf"),
        fallbackTitle: "README.pdf"
      ),
      session: session
    )

    let coordinator = view.makeCoordinator()
    let host = FilePreviewNativeHostContainer()
    XCTAssertFalse(session.isReleased)

    FilePreviewNativeHost.dismantleNSView(host, coordinator: coordinator)

    XCTAssertTrue(session.isReleased)
  }

  func testNativePreviewUsesInjectedPaneScopedSession() throws {
    let session = FilePreviewNativeSession(
      accepts: { _ in true },
      hostProvider: { _ in NSView() }
    )
    var requestedPaneIDs: [PaneContentID] = []
    let view = FilePreviewPaneView(
      request: try previewRequest(),
      state: .ready(
        .native(
          FilePreviewNativeContent(
            url: URL(fileURLWithPath: "/workspace/README.pdf"),
            fallbackTitle: "README.pdf"
          ))),
      nativeSessionProvider: { paneID in
        requestedPaneIDs.append(paneID)
        return session
      },
      dispatch: { _ in .succeeded(ActionDispatchReceipt(actionID: "unused")) }
    )

    XCTAssertEqual(
      view.nativePresentation(
        for: FilePreviewNativeContent(
          url: URL(fileURLWithPath: "/workspace/README.pdf"),
          fallbackTitle: "README.pdf"
        )),
      .host
    )

    XCTAssertEqual(requestedPaneIDs, ["pane-1"])
  }

  func testNativePreviewUsesDefaultHostForLocalFileURL() throws {
    let view = FilePreviewPaneView(
      request: try previewRequest(),
      state: .ready(
        .native(
          FilePreviewNativeContent(
            url: URL(fileURLWithPath: "/workspace/README.pdf"),
            fallbackTitle: "README.pdf"
          ))),
      dispatch: { _ in .succeeded(ActionDispatchReceipt(actionID: "unused")) }
    )

    XCTAssertEqual(
      view.nativePresentation(
        for: FilePreviewNativeContent(
          url: URL(fileURLWithPath: "/workspace/README.pdf"),
          fallbackTitle: "README.pdf"
        )),
      .host
    )
  }

  func testNativePreviewKeepsDefaultFallbackForNonLocalURLs() throws {
    let view = FilePreviewPaneView(
      request: try previewRequest(),
      state: .ready(
        .native(
          FilePreviewNativeContent(
            url: URL(string: "https://example.com/README.pdf"),
            fallbackTitle: "README.pdf"
          ))),
      dispatch: { _ in .succeeded(ActionDispatchReceipt(actionID: "unused")) }
    )

    XCTAssertEqual(
      view.nativePresentation(
        for: FilePreviewNativeContent(
          url: URL(string: "https://example.com/README.pdf"),
          fallbackTitle: "README.pdf"
        )),
      .metadata(title: "Native preview unavailable", message: "README.pdf")
    )
  }

  func testNativePreviewKeepsDefaultFallbackForNilURL() throws {
    let view = FilePreviewPaneView(
      request: try previewRequest(),
      state: .ready(
        .native(
          FilePreviewNativeContent(
            url: nil,
            fallbackTitle: "README.pdf"
          ))),
      dispatch: { _ in .succeeded(ActionDispatchReceipt(actionID: "unused")) }
    )

    XCTAssertEqual(
      view.nativePresentation(
        for: FilePreviewNativeContent(
          url: nil,
          fallbackTitle: "README.pdf"
        )),
      .metadata(title: "Native preview unavailable", message: "README.pdf")
    )
  }

  func testNativeAcceptanceCheckDoesNotCreateHostView() throws {
    var acceptanceChecks = 0
    var hostCreations = 0
    let session = FilePreviewNativeSession(
      accepts: { _ in
        acceptanceChecks += 1
        return true
      },
      hostProvider: { _ in
        hostCreations += 1
        return NSView()
      }
    )
    let view = FilePreviewPaneView(
      request: try previewRequest(),
      state: .ready(
        .native(
          FilePreviewNativeContent(
            url: URL(fileURLWithPath: "/workspace/README.pdf"),
            fallbackTitle: "README.pdf"
          ))),
      nativeSessionProvider: { _ in session },
      dispatch: { _ in .succeeded(ActionDispatchReceipt(actionID: "unused")) }
    )

    XCTAssertEqual(
      view.nativePresentation(
        for: FilePreviewNativeContent(
          url: URL(fileURLWithPath: "/workspace/README.pdf"),
          fallbackTitle: "README.pdf"
        )),
      .host
    )

    XCTAssertEqual(acceptanceChecks, 1)
    XCTAssertEqual(hostCreations, 0)
  }

  func testNativeHostContainerReplacesHostWhenContentChanges() throws {
    var hostCreations: [String] = []
    let session = FilePreviewNativeSession(
      accepts: { _ in true },
      hostProvider: { content in
        hostCreations.append(content.fallbackTitle)
        let host = NSView()
        host.identifier = NSUserInterfaceItemIdentifier(content.fallbackTitle)
        return host
      }
    )
    let container = FilePreviewNativeHostContainer()
    let first = FilePreviewNativeContent(
      url: URL(fileURLWithPath: "/workspace/first.pdf"),
      fallbackTitle: "first.pdf"
    )
    let second = FilePreviewNativeContent(
      url: URL(fileURLWithPath: "/workspace/second.pdf"),
      fallbackTitle: "second.pdf"
    )

    container.update(state: first, session: session)
    let firstHost = try XCTUnwrap(container.subviews.first)
    container.update(state: first, session: session)
    container.update(state: second, session: session)

    XCTAssertEqual(hostCreations, ["first.pdf", "second.pdf"])
    XCTAssertEqual(container.subviews.map(\.identifier?.rawValue), ["second.pdf"])
    XCTAssertNil(firstHost.superview)
  }

  func testNativePreviewRendersMetadataFallbackWhenSessionRefusesHost() throws {
    var hostCreations = 0
    let session = FilePreviewNativeSession(
      accepts: { _ in false },
      hostProvider: { _ in
        hostCreations += 1
        return NSView()
      }
    )
    let view = FilePreviewPaneView(
      request: try previewRequest(),
      state: .ready(
        .native(
          FilePreviewNativeContent(
            url: URL(fileURLWithPath: "/workspace/README.pdf"),
            fallbackTitle: "README.pdf"
          ))),
      nativeSessionProvider: { _ in session },
      dispatch: { _ in .succeeded(ActionDispatchReceipt(actionID: "unused")) }
    )

    let presentation = view.nativePresentation(
      for: FilePreviewNativeContent(
        url: URL(fileURLWithPath: "/workspace/README.pdf"),
        fallbackTitle: "README.pdf"
      ))

    XCTAssertEqual(
      presentation,
      .metadata(title: "Native preview unavailable", message: "README.pdf")
    )
    XCTAssertEqual(hostCreations, 0)
  }

  private func previewRequest() throws -> PaneContentRenderRequest {
    let context = FilePreviewPaneContext(
      location: try LocalFileLocation(path: "/workspace/README.md"),
      metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .text)
    )
    let pane = PaneContentRecord(
      id: "pane-1",
      displayIndex: 1,
      kind: .filePreview,
      filePreviewContext: context,
      fallbackTitle: "Preview"
    )
    return PaneContentRenderRequest(
      paneContentID: pane.id,
      displayIndex: pane.displayIndex,
      title: pane.effectiveTitle,
      kind: pane.kind,
      paneContent: pane,
      isFocused: true
    )
  }

  private func render<V: View>(view: V, size: CGSize) throws -> NSBitmapImageRep {
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()

    let bitmap = try XCTUnwrap(
      host.bitmapImageRepForCachingDisplay(in: host.bounds),
      "Expected hosting view to create a bitmap representation"
    )
    host.cacheDisplay(in: host.bounds, to: bitmap)
    return bitmap
  }

  private func isWhite(_ color: NSColor?) -> Bool {
    guard let color = color?.usingColorSpace(.deviceRGB) else {
      return false
    }
    return color.redComponent > 0.9 && color.greenComponent > 0.9 && color.blueComponent > 0.9
  }

  private func isRed(_ color: NSColor?) -> Bool {
    guard let color = color?.usingColorSpace(.deviceRGB) else {
      return false
    }
    return color.redComponent > 0.7 && color.greenComponent < 0.3 && color.blueComponent < 0.3
  }

}

extension NSBitmapImageRep {
  fileprivate func colorAt(x: Int, yFromTop: Int) -> NSColor? {
    colorAt(x: x, y: yFromTop)
  }
}
