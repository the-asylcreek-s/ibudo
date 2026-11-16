import XCTest

@testable import IbudoAppShell
import IbudoCore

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
}
