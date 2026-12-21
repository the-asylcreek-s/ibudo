import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import PDFKit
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

  func testMarkdownTextOffersRenderedPreviewControl() throws {
    let view = FilePreviewPaneView(
      request: try previewRequest(path: "/workspace/README.md"),
      state: .ready(.text(FilePreviewTextContent(text: "# Title"))),
      dispatch: { _ in .succeeded(ActionDispatchReceipt(actionID: "unused")) }
    )

    XCTAssertEqual(view.textPresentation.capabilities, [.wrappedSource, .renderedMarkdown])
  }

  func testMarkdownTextPresentationIncludesLocalSourceLocation() throws {
    let view = FilePreviewPaneView(
      request: try previewRequest(path: "/workspace/docs/index.md", rootPath: "/workspace"),
      state: .ready(.text(FilePreviewTextContent(text: "# Title"))),
      dispatch: { _ in .succeeded(ActionDispatchReceipt(actionID: "unused")) }
    )

    XCTAssertEqual(
      view.textPresentation.source,
      FilePreviewMarkdownSource(
        local: try LocalFileLocation(path: "/workspace/docs/index.md", rootPath: "/workspace"))
    )
  }

  func testNonMarkdownTextDoesNotOfferRenderedPreviewControl() throws {
    let view = FilePreviewPaneView(
      request: try previewRequest(path: "/workspace/notes.txt"),
      state: .ready(.text(FilePreviewTextContent(text: "# Title"))),
      dispatch: { _ in .succeeded(ActionDispatchReceipt(actionID: "unused")) }
    )

    XCTAssertEqual(view.textPresentation.capabilities, [.wrappedSource])
  }

  func testTruncatedMarkdownDoesNotOfferRenderedPreviewControl() throws {
    let view = FilePreviewPaneView(
      request: try previewRequest(path: "/workspace/README.md"),
      state: .ready(
        .text(
          FilePreviewTextContent(
            text: "# Partial",
            availability: .truncated(availableBytes: 9, totalBytes: 18)
          ))),
      dispatch: { _ in .succeeded(ActionDispatchReceipt(actionID: "unused")) }
    )

    XCTAssertEqual(view.textPresentation.capabilities, [.wrappedSource])
  }

  func testMarkdownPreviewPresentationSwitchesBetweenSourceAndRenderedText() throws {
    let content = FilePreviewTextContent(text: "# Title")
    let view = FilePreviewPaneView(
      request: try previewRequest(path: "/workspace/README.md"),
      state: .ready(.text(content)),
      dispatch: { _ in .succeeded(ActionDispatchReceipt(actionID: "unused")) }
    )

    XCTAssertEqual(
      view.textPresentation.presentation(mode: .source),
      .text(title: "README.md", text: "# Title")
    )
    XCTAssertEqual(
      view.textPresentation.presentation(mode: .renderedMarkdown),
      .renderedMarkdown(title: "README.md", text: "# Title")
    )
  }

  func testRenderedMarkdownContentCacheReusesParsedContentAndEvictsLeastRecentEntry() throws {
    var parsedMarkdown: [String] = []
    let cache = FilePreviewRenderedMarkdownContentCache(limit: 2) { markdown, _ in
      parsedMarkdown.append(markdown)
      return FilePreviewRenderedMarkdownContent(markdown: markdown)
    }

    XCTAssertEqual(cache.content(for: "# One")?.plainText, "One")
    XCTAssertEqual(cache.content(for: "# One")?.plainText, "One")
    XCTAssertEqual(cache.content(for: "# Two")?.plainText, "Two")
    XCTAssertEqual(cache.content(for: "# Three")?.plainText, "Three")
    XCTAssertEqual(cache.content(for: "# One")?.plainText, "One")
    XCTAssertEqual(parsedMarkdown, ["# One", "# Two", "# Three", "# One"])
  }

  func testRenderedMarkdownContentCacheSeparatesLocalSourceURLs() throws {
    var parsedSources: [FilePreviewMarkdownSource?] = []
    let markdown = "[Link](child.md)"
    let firstSource = URL(fileURLWithPath: "/workspace/docs/one.md")
    let secondSource = URL(fileURLWithPath: "/workspace/notes/two.md")
    let cache = FilePreviewRenderedMarkdownContentCache(limit: 3) { markdown, source in
      parsedSources.append(source)
      return FilePreviewRenderedMarkdownContent(markdown: markdown, source: source)
    }

    XCTAssertNotNil(cache.content(for: markdown, sourceURL: firstSource))
    XCTAssertNotNil(cache.content(for: markdown, sourceURL: secondSource))
    XCTAssertNotNil(cache.content(for: markdown, sourceURL: firstSource))

    XCTAssertEqual(
      parsedSources,
      [
        FilePreviewMarkdownSource(local: try LocalFileLocation(path: firstSource.path)),
        FilePreviewMarkdownSource(local: try LocalFileLocation(path: secondSource.path)),
      ])
  }

  func testRenderedMarkdownContentPreservesDocumentBlockBoundaries() throws {
    let content = try XCTUnwrap(
      FilePreviewRenderedMarkdownContent(
        markdown: """
          # Ibudo Architecture Decisions

          This index links to the individual architecture decision records.

          - [App State And Pane Model](architecture-decisions/01-app-state-and-pane-model.md)
          - [Bonsplit Integration](architecture-decisions/02-bonsplit-integration.md)
          """
      ))

    XCTAssertEqual(
      content.plainText,
      """
      Ibudo Architecture Decisions

      This index links to the individual architecture decision records.

      App State And Pane Model
      Bonsplit Integration
      """
    )
  }

  func testRenderedMarkdownContentModelsPipeTablesAsTableBlocks() throws {
    let content = try XCTUnwrap(
      FilePreviewRenderedMarkdownContent(
        markdown: """
          | Task | Status |
          | --- | --- |
          | file-preview.01 | Complete |
          | markdown-preview.01 | In progress |
          """
      ))

    guard case .table(let table) = content.blocks.first else {
      return XCTFail("Expected a native table block")
    }

    XCTAssertEqual(table.headerPlainText, ["Task", "Status"])
    XCTAssertEqual(
      table.bodyPlainText,
      [
        ["file-preview.01", "Complete"],
        ["markdown-preview.01", "In progress"],
      ])
    XCTAssertFalse(content.plainText.contains("---"))
  }

  func testRenderedMarkdownTableLayoutUsesFixedWrappingWidthAndPadsRows() throws {
    let longEvidence = String(repeating: "wrapped evidence ", count: 24)
    let table = FilePreviewRenderedMarkdownTable(
      header: [
        AttributedString("Task"),
        AttributedString("Evidence"),
        AttributedString("Result"),
      ],
      body: [
        [
          AttributedString("markdown-preview.01"),
          AttributedString(longEvidence),
        ],
        [
          AttributedString("markdown-preview.02"),
          AttributedString("short"),
          AttributedString("done"),
        ],
      ]
    )

    let layout = FilePreviewMarkdownTableLayout(table: table)

    XCTAssertEqual(layout.columnCount, 3)
    XCTAssertEqual(layout.rows.map(\.cells.count), [3, 3, 3])
    XCTAssertEqual(layout.rows.map(\.isHeader), [true, false, false])
    XCTAssertEqual(String(layout.rows[1].cells[1].characters), longEvidence)
    XCTAssertEqual(String(layout.rows[1].cells[2].characters), "")
    XCTAssertEqual(layout.rowSizing, .expandsToTallestWrappedCell)
  }

  func testRenderedMarkdownInlineRendererPreservesLinkAttributes() throws {
    let content = try XCTUnwrap(
      FilePreviewRenderedMarkdownContent(
        markdown: "[OpenAI](https://openai.com) docs"
      ))

    guard case .paragraph(let text) = content.blocks.first else {
      return XCTFail("Expected a paragraph block")
    }

    XCTAssertEqual(String(text.characters), "OpenAI docs")
    XCTAssertEqual(text.runs.first?.link?.absoluteString, "https://openai.com")
  }

  func testRenderedMarkdownInlineRendererResolvesRelativeLinksFromLocalSourceFile() throws {
    let content = try XCTUnwrap(
      FilePreviewRenderedMarkdownContent(
        markdown: "[ADR](architecture/01.md)",
        sourceURL: URL(fileURLWithPath: "/workspace/docs/index.md")
      ))

    guard case .paragraph(let text) = content.blocks.first else {
      return XCTFail("Expected a paragraph block")
    }

    XCTAssertEqual(String(text.characters), "ADR")
    XCTAssertEqual(
      text.runs.first?.link,
      URL(fileURLWithPath: "/workspace/docs/architecture/01.md")
    )
  }

  func testRenderedMarkdownRelativeFileLinkInsideRootDispatchesFilePreviewOpen() throws {
    let source = try LocalFileLocation(path: "/workspace/docs/index.md", rootPath: "/workspace")
    let content = try XCTUnwrap(
      FilePreviewRenderedMarkdownContent(
        markdown: "[ADR](architecture/01.md)",
        sourceLocation: source
      ))

    let link = try XCTUnwrap(firstLink(in: content))
    let request = try XCTUnwrap(
      FilePreviewMarkdownLinkActivation.filePreviewRequest(for: link, sourceLocation: source)
    )

    XCTAssertEqual(link, URL(fileURLWithPath: "/workspace/docs/architecture/01.md"))
    XCTAssertEqual(
      request,
      ActionRequest(
        id: "file_preview.open",
        payload: [
          "path": .string("/workspace/docs/architecture/01.md"),
          "root_path": .string("/workspace"),
        ])
    )
  }

  func testRenderedMarkdownParentTraversalOutsideRootIsNotClickable() throws {
    let source = try LocalFileLocation(
      path: "/workspace/docs/index.md", rootPath: "/workspace/docs")
    let content = try XCTUnwrap(
      FilePreviewRenderedMarkdownContent(
        markdown: "[Outside](../outside.md)",
        sourceLocation: source
      ))

    XCTAssertNil(firstLink(in: content))
  }

  func testRenderedMarkdownAbsoluteLocalLinksOutsideRootAreNotClickable() throws {
    let source = try LocalFileLocation(path: "/workspace/docs/index.md", rootPath: "/workspace")

    for markdown in ["[Etc](/etc/passwd)", "[Etc](file:///etc/passwd)"] {
      let content = try XCTUnwrap(
        FilePreviewRenderedMarkdownContent(markdown: markdown, sourceLocation: source))

      XCTAssertNil(firstLink(in: content))
    }
  }

  func testRenderedMarkdownHttpLinksRemainClickableURLs() throws {
    let source = try LocalFileLocation(path: "/workspace/docs/index.md", rootPath: "/workspace")
    let content = try XCTUnwrap(
      FilePreviewRenderedMarkdownContent(
        markdown: "[OpenAI](https://openai.com/docs)",
        sourceLocation: source
      ))

    let link = try XCTUnwrap(firstLink(in: content))

    XCTAssertEqual(link.absoluteString, "https://openai.com/docs")
    XCTAssertNil(
      FilePreviewMarkdownLinkActivation.filePreviewRequest(for: link, sourceLocation: source))
  }

  func testRenderedMarkdownInlineRendererDoesNotLinkRelativeDestinationsWithoutLocalSource()
    throws
  {
    let content = try XCTUnwrap(
      FilePreviewRenderedMarkdownContent(markdown: "[ADR](architecture/01.md)")
    )

    guard case .paragraph(let text) = content.blocks.first else {
      return XCTFail("Expected a paragraph block")
    }

    XCTAssertEqual(String(text.characters), "ADR")
    XCTAssertNil(text.runs.first?.link)
  }

  func testRenderedMarkdownContentKeepsHtmlLiteral() throws {
    let content = try XCTUnwrap(
      FilePreviewRenderedMarkdownContent(markdown: "<span>raw</span>")
    )

    XCTAssertEqual(content.plainText, "<span>raw</span>")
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
    XCTAssertEqual(scrollView.contentView.bounds.origin.x, 0, accuracy: 0.5)
    XCTAssertEqual(scrollView.contentView.bounds.origin.y, 0, accuracy: 0.5)
  }

  func testTextPreviewContentIndexesLineMetadata() {
    let longLine = String(repeating: "wide ", count: 120)
    let content = FilePreviewTextContent(text: "alpha\n\(longLine)\nlast\n")

    XCTAssertEqual(content.lineCount, 4)
    XCTAssertEqual(content.longestLineUTF16Length, (longLine as NSString).length)
    XCTAssertEqual(content.lineText(number: 1), "alpha")
    XCTAssertEqual(content.lineText(number: 2), longLine)
    XCTAssertEqual(content.lineText(number: 4), "")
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

  func testTextPreviewClampsScrollPositionWhenContentFitsViewport() {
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

  func testNativeHostContainerRefreshesInPlaceWhenVersionChangesUnderTheSameLease() throws {
    var hostCreations = 0
    var refreshed: [NSView] = []
    let session = FilePreviewNativeSession(
      accepts: { _ in true },
      hostProvider: { _ in
        hostCreations += 1
        return NSView()
      },
      refreshHost: { refreshed.append($0) }
    )
    let container = FilePreviewNativeHostContainer()
    let lease = FilePreviewResourceLease(url: URL(fileURLWithPath: "/workspace/a.pdf")) {}
    let url = URL(fileURLWithPath: "/workspace/a.pdf")
    func content(
      _ version: String, url: URL = url, lease: FilePreviewResourceLease? = lease
    ) -> FilePreviewNativeContent {
      FilePreviewNativeContent(
        url: url, fallbackTitle: "a.pdf", resourceLease: lease, version: version)
    }

    container.update(state: content("1"), session: session)
    let host = try XCTUnwrap(container.subviews.first)
    container.update(state: content("2"), session: session)

    XCTAssertEqual(hostCreations, 1)
    XCTAssertEqual(refreshed, [host])
    XCTAssertTrue(container.subviews.first === host)

    let otherLease = FilePreviewResourceLease(url: url) {}
    container.update(state: content("3", lease: otherLease), session: session)
    XCTAssertEqual(hostCreations, 2)
    XCTAssertFalse(container.subviews.first === host)

    container.update(
      state: content("3", url: URL(fileURLWithPath: "/workspace/b.pdf"), lease: otherLease),
      session: session)
    XCTAssertEqual(hostCreations, 3)
    XCTAssertEqual(refreshed.count, 1)
  }

  func testPDFPreviewReloadsInPlaceOnTheSamePage() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("preview.pdf")
    func writePDF(pages: Int, width: CGFloat) {
      var box = CGRect(x: 0, y: 0, width: width, height: 300)
      let context = CGContext(url as CFURL, mediaBox: &box, nil)!
      for _ in 0..<pages {
        context.beginPDFPage(nil)
        context.endPDFPage()
      }
      context.closePDF()
    }
    writePDF(pages: 6, width: 200)
    let session = FilePreviewNativeSession.quickLook()
    let pdf = try XCTUnwrap(
      session.makeHost(for: FilePreviewNativeContent(url: url, fallbackTitle: "a.pdf"))
        as? FilePreviewPDFView)
    pdf.frame = CGRect(x: 0, y: 0, width: 200, height: 300)
    let fourth = try XCTUnwrap(pdf.document?.page(at: 3))
    pdf.go(to: PDFDestination(page: fourth, at: CGPoint(x: 0, y: 150)))

    let shownDocument = pdf.document

    writePDF(pages: 7, width: 210)
    session.refreshHost(pdf)

    let document = try XCTUnwrap(pdf.document)
    XCTAssertTrue(document === shownDocument, "replacing the document blanks the view while it renders")
    XCTAssertEqual(document.pageCount, 7)
    XCTAssertEqual(pdf.currentPage.map(document.index(for:)), 3)
    XCTAssertEqual(pdf.currentPage?.bounds(for: .mediaBox).width, 210)
  }

  func testRecreatedPDFHostReturnsToTheRememberedPage() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("preview.pdf")
    var box = CGRect(x: 0, y: 0, width: 200, height: 300)
    let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
    for _ in 0..<6 {
      context.beginPDFPage(nil)
      context.endPDFPage()
    }
    context.closePDF()
    let content = FilePreviewNativeContent(url: url, fallbackTitle: "a.pdf")
    let memory = FilePreviewPDFPositionMemory()

    let first = FilePreviewNativeHostContainer()
    first.frame = CGRect(x: 0, y: 0, width: 200, height: 300)
    first.update(state: content, session: .quickLook(pdfPosition: memory))
    let pdf = try XCTUnwrap(first.subviews.first as? FilePreviewPDFView)
    pdf.frame = first.bounds
    let fourth = try XCTUnwrap(pdf.document?.page(at: 3))
    pdf.go(to: PDFDestination(page: fourth, at: CGPoint(x: 0, y: 150)))
    first.release()

    let second = FilePreviewNativeHostContainer()
    second.frame = first.frame
    second.update(state: content, session: .quickLook(pdfPosition: memory))
    let recreated = try XCTUnwrap(second.subviews.first as? FilePreviewPDFView)
    recreated.frame = second.bounds

    let document = try XCTUnwrap(recreated.document)
    XCTAssertEqual(recreated.currentPage.map(document.index(for:)), 3)
  }

  func testAnotherPDFInThePaneOpensOnItsFirstPage() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    func writePDF(named name: String) throws -> URL {
      let url = directory.appendingPathComponent(name)
      var box = CGRect(x: 0, y: 0, width: 200, height: 300)
      let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
      for _ in 0..<6 {
        context.beginPDFPage(nil)
        context.endPDFPage()
      }
      context.closePDF()
      return url
    }
    let memory = FilePreviewPDFPositionMemory()
    let first = FilePreviewNativeHostContainer()
    first.frame = CGRect(x: 0, y: 0, width: 200, height: 300)
    first.update(
      state: FilePreviewNativeContent(url: try writePDF(named: "a.pdf"), fallbackTitle: "a.pdf"),
      session: .quickLook(pdfPosition: memory))
    let pdf = try XCTUnwrap(first.subviews.first as? FilePreviewPDFView)
    pdf.frame = first.bounds
    pdf.go(to: PDFDestination(page: try XCTUnwrap(pdf.document?.page(at: 3)), at: .zero))
    // The pane already moved to b.pdf when the view of a.pdf is released.
    first.release()

    let second = FilePreviewNativeHostContainer()
    second.frame = first.frame
    second.update(
      state: FilePreviewNativeContent(url: try writePDF(named: "b.pdf"), fallbackTitle: "b.pdf"),
      session: .quickLook(pdfPosition: memory))
    let other = try XCTUnwrap(second.subviews.first as? FilePreviewPDFView)
    other.frame = second.bounds

    let document = try XCTUnwrap(other.document)
    XCTAssertEqual(other.currentPage.map(document.index(for:)), 0)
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

  private func previewRequest(
    path: String = "/workspace/README.md",
    rootPath: String? = nil
  ) throws -> PaneContentRenderRequest {
    let context = FilePreviewPaneContext(
      location: try LocalFileLocation(path: path, rootPath: rootPath),
      metadata: FilePreviewPersistedMetadata(
        displayName: URL(fileURLWithPath: path).lastPathComponent,
        detectedType: .text
      )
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
      isKeyboardFocused: true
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

  private func firstLink(in content: FilePreviewRenderedMarkdownContent) -> URL? {
    guard case .paragraph(let text) = content.blocks.first else {
      return nil
    }
    return text.runs.first { $0.link != nil }?.link
  }

}

extension NSBitmapImageRep {
  fileprivate func colorAt(x: Int, yFromTop: Int) -> NSColor? {
    colorAt(x: x, y: yFromTop)
  }
}
