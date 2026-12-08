import XCTest

@testable import IbudoAppShell
import IbudoCore

@MainActor
final class FilePreviewMarkdownRichContentTests: XCTestCase {
  func testTableKeepsColumnAlignments() throws {
    let content = try XCTUnwrap(
      FilePreviewRenderedMarkdownContent(
        markdown: """
          | A | B | C | D |
          |:--|:-:|--:|---|
          | 1 | 2 | 3 | 4 |
          """))
    guard case .table(let table) = content.blocks.first else {
      return XCTFail("Expected a table block")
    }

    XCTAssertEqual(
      FilePreviewMarkdownTableLayout(table: table).columnAlignments,
      [.leading, .center, .trailing, .leading])
  }

  func testHeadingAnchorLinksResolveToTopLevelBlocks() throws {
    let content = try XCTUnwrap(
      FilePreviewRenderedMarkdownContent(
        markdown: """
          [Jump](#setup-notes)

          ## Setup Notes!

          ## Setup Notes
          """))
    guard case .paragraph(let text) = content.blocks.first else {
      return XCTFail("Expected a paragraph block")
    }
    let link = try XCTUnwrap(text.runs.first { $0.link != nil }?.link)
    let anchor = try XCTUnwrap(FilePreviewMarkdownLinkResolver.documentAnchor(from: link))

    XCTAssertEqual(content.anchorBlockIndices[anchor], 1)
    XCTAssertEqual(content.anchorBlockIndices["setup-notes-1"], 2)
  }

  func testStandaloneImagesBecomeImageBlocksAndInlineImagesStayLinks() throws {
    let source = try LocalFileLocation(path: "/workspace/docs/index.md", rootPath: "/workspace")
    let content = try XCTUnwrap(
      FilePreviewRenderedMarkdownContent(
        markdown: """
          ![Diagram](diagram.png)

          See ![icon](icon.png) here.
          """,
        sourceLocation: source))

    XCTAssertEqual(
      content.blocks.first,
      .images([
        FilePreviewRenderedMarkdownImage(
          altText: "Diagram", url: URL(fileURLWithPath: "/workspace/docs/diagram.png"))
      ]))
    guard case .paragraph = content.blocks.last else {
      return XCTFail("Expected inline image to stay in its paragraph")
    }
  }

  func testFootnoteReferencesLinkToDefinitionsMovedToTheEnd() throws {
    let content = try XCTUnwrap(
      FilePreviewRenderedMarkdownContent(
        markdown: """
          Claim[^1] and [^missing].

          [^1]: The source.

          After.
          """))
    guard case .paragraph(let text) = content.blocks.first else {
      return XCTFail("Expected a paragraph block")
    }

    XCTAssertEqual(String(text.characters), "Claim1 and [^missing].")
    XCTAssertEqual(text.runs.first { $0.link != nil }?.link?.absoluteString, "#fn-1")
    XCTAssertEqual(content.blocks.count, 4)
    XCTAssertEqual(content.blocks[2], .thematicBreak)
    guard case .footnote(let id, let note) = content.blocks[3] else {
      return XCTFail("Expected the footnote definition last")
    }
    XCTAssertEqual(id, "1")
    XCTAssertEqual(String(note.characters), "The source.")
    XCTAssertEqual(content.anchorBlockIndices["fn-1"], 3)
  }

  func testDetailsHtmlWrapsFollowingMarkdownUntilClosingTag() throws {
    let content = try XCTUnwrap(
      FilePreviewRenderedMarkdownContent(
        markdown: """
          <details>
          <summary>More <b>info</b></summary>

          Hidden **markdown**.

          </details>

          Visible.
          """))

    XCTAssertEqual(content.blocks.count, 2)
    guard case .details(let summary, let blocks) = content.blocks.first else {
      return XCTFail("Expected a details block")
    }
    XCTAssertEqual(summary, "More info")
    XCTAssertEqual(blocks.map(\.plainText), ["Hidden markdown."])
  }

  // MARK: - Documents on another host

  private func remoteSource() throws -> FilePreviewMarkdownSource {
    FilePreviewMarkdownSource(
      location: .remote(
        try RemoteFileLocation(
          sourcePaneContentID: "ssh-1",
          launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "book"),
          rootPath: "/project", path: "/project/docs/readme.md")),
      isOnViewerDisk: false)
  }

  private func ownerLocalSource() throws -> FilePreviewMarkdownSource {
    FilePreviewMarkdownSource(
      location: .local(
        try LocalFileLocation(path: "/project/docs/readme.md", rootPath: "/project")),
      isOnViewerDisk: false)
  }

  private func links(_ markdown: String, source: FilePreviewMarkdownSource) throws -> [URL] {
    let content = try XCTUnwrap(FilePreviewRenderedMarkdownContent(markdown: markdown, source: source))
    var urls: [URL] = []
    for block in content.blocks {
      switch block {
      case .paragraph(let text): urls += text.runs.compactMap(\.link)
      case .images(let images): urls += images.compactMap(\.url)
      default: break
      }
    }
    return urls
  }

  func testRemoteDocumentLinksAndImagesUsePrivateSchemeNeverFileURLs() throws {
    let source = try remoteSource()
    let urls = try links(
      """
      [Rel](sub/a.md) [Abs](/project/b.md) [File](file:///project/c.md) [Up](../d.md)

      ![Diagram](img/a.png)

      ![Absolute](/project/img/b.png)
      """, source: source)

    XCTAssertEqual(urls.count, 6)
    XCTAssertTrue(urls.allSatisfy { $0.scheme == FilePreviewMarkdownHostURL.scheme && !$0.isFileURL })
    XCTAssertEqual(
      urls.compactMap(FilePreviewMarkdownHostURL.path(from:)),
      [
        "/project/docs/sub/a.md", "/project/b.md", "/project/c.md", "/project/d.md",
        "/project/docs/img/a.png", "/project/img/b.png",
      ])
  }

  func testRemoteDocumentRejectsOutOfRootTargets() throws {
    let urls = try links(
      """
      [Etc](/etc/passwd) [Up](../../x.md) [File](file:///etc/passwd) [Host](//evil/x)

      ![Out](../../secret.png)
      """, source: try remoteSource())

    XCTAssertEqual(urls, [])
  }

  func testRemoteDocumentKeepsWebLinksAndNeverTouchesViewerPaths() throws {
    let source = try remoteSource()
    let web = try links("[Docs](https://example.test/a)", source: source)
    XCTAssertEqual(web.map(\.absoluteString), ["https://example.test/a"])
    XCTAssertNil(FilePreviewMarkdownLinkActivation.filePreviewRequest(for: web[0], source: source, paneID: "p"))

    // A file URL, even a hand-built one, never opens a path on this Mac from a remote document.
    XCTAssertNil(
      FilePreviewMarkdownLinkActivation.filePreviewRequest(
        for: URL(fileURLWithPath: "/project/docs/a.md"), source: source, paneID: "p"))
    XCTAssertNil(
      FilePreviewMarkdownLinkActivation.filePreviewRequest(
        for: URL(fileURLWithPath: "/project/docs/a.md"), source: try ownerLocalSource(), paneID: "p"))
  }

  func testRemoteLinkActivationOpensSiblingFromThePanesOwnLocation() throws {
    let source = try remoteSource()
    let link = try XCTUnwrap(links("[A](../a.md)", source: source).first)

    XCTAssertEqual(
      FilePreviewMarkdownLinkActivation.filePreviewRequest(for: link, source: source, paneID: "pane-7"),
      ActionRequest(
        id: "file_preview.open_remote_sibling",
        payload: ["pane_id": .string("pane-7"), "path": .string("/project/a.md")]))
    XCTAssertNil(
      FilePreviewMarkdownLinkActivation.filePreviewRequest(for: link, source: source, paneID: nil))
  }

  func testHostURLFromAnotherDocumentIsRevalidatedAgainstTheClickedSource() throws {
    let escaping = try XCTUnwrap(FilePreviewMarkdownHostURL.url(forAbsolutePath: "/etc/passwd"))

    XCTAssertNil(
      FilePreviewMarkdownLinkActivation.filePreviewRequest(
        for: escaping, source: try remoteSource(), paneID: "p"))
    XCTAssertNil(
      FilePreviewMarkdownLinkActivation.filePreviewRequest(
        for: escaping, source: FilePreviewMarkdownSource(local: try LocalFileLocation(path: "/a/b.md")),
        paneID: "p"))
  }

  func testOwnerLocalDocumentUsesPrivateSchemeAndOpensThroughFilePreviewOpen() throws {
    let source = try ownerLocalSource()
    let urls = try links("[A](a.md)\n\n![I](i.png)", source: source)

    XCTAssertEqual(urls.compactMap(FilePreviewMarkdownHostURL.path(from:)), ["/project/docs/a.md", "/project/docs/i.png"])
    XCTAssertTrue(urls.allSatisfy { !$0.isFileURL })
    XCTAssertEqual(
      FilePreviewMarkdownLinkActivation.filePreviewRequest(for: urls[0], source: source, paneID: "p"),
      ActionRequest(
        id: "file_preview.open",
        payload: ["path": .string("/project/docs/a.md"), "root_path": .string("/project")]))
  }

  func testViewerDiskDocumentKeepsFileURLs() throws {
    let source = FilePreviewMarkdownSource(
      local: try LocalFileLocation(path: "/workspace/docs/index.md", rootPath: "/workspace"))
    let urls = try links("[A](a.md)", source: source)

    XCTAssertEqual(urls, [URL(fileURLWithPath: "/workspace/docs/a.md")])
    XCTAssertNil(
      FilePreviewMarkdownLinkActivation.filePreviewRequest(
        for: try XCTUnwrap(FilePreviewMarkdownHostURL.url(forAbsolutePath: "/workspace/x.md")),
        source: source, paneID: "p"))
  }

  func testHostURLRoundTripsAwkwardPaths() throws {
    for path in ["/p/a b.png", "/p/a#b.png", "/p/a?b.png", "/p/caf\u{e9}.png", "/p/100%.png"] {
      let url = try XCTUnwrap(FilePreviewMarkdownHostURL.url(forAbsolutePath: path))
      XCTAssertEqual(FilePreviewMarkdownHostURL.path(from: url), path)
    }
  }
}
