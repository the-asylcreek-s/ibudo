import Foundation
import IbudoCore
import Markdown
import SwiftUI

public struct FilePreviewRenderedMarkdownListItem: Equatable {
  public enum Checkbox: Equatable {
    case checked
    case unchecked
  }

  public let checkbox: Checkbox?
  public let blocks: [FilePreviewRenderedMarkdownBlock]

  public init(checkbox: Checkbox?, blocks: [FilePreviewRenderedMarkdownBlock]) {
    self.checkbox = checkbox
    self.blocks = blocks
  }
}

public enum FilePreviewMarkdownColumnAlignment: Equatable {
  case leading
  case center
  case trailing
}

public struct FilePreviewRenderedMarkdownImage: Equatable {
  public let altText: String
  public let url: URL?

  public init(altText: String, url: URL?) {
    self.altText = altText
    self.url = url
  }
}

public struct FilePreviewRenderedMarkdownTable: Equatable {
  public let header: [AttributedString]
  public let body: [[AttributedString]]
  public let columnAlignments: [FilePreviewMarkdownColumnAlignment]

  public init(
    header: [AttributedString],
    body: [[AttributedString]],
    columnAlignments: [FilePreviewMarkdownColumnAlignment] = []
  ) {
    self.header = header
    self.body = body
    self.columnAlignments = columnAlignments
  }

  public var headerPlainText: [String] {
    header.map(Self.plainText)
  }

  public var bodyPlainText: [[String]] {
    body.map { row in row.map(Self.plainText) }
  }

  public var plainText: String {
    ([headerPlainText] + bodyPlainText)
      .map { $0.joined(separator: "\t") }
      .joined(separator: "\n")
  }

  private static func plainText(_ value: AttributedString) -> String {
    String(value.characters)
  }
}

struct FilePreviewMarkdownTableLayout: Equatable {
  enum RowSizing: Equatable {
    case expandsToTallestWrappedCell
  }

  let columnCount: Int
  let columnAlignments: [FilePreviewMarkdownColumnAlignment]
  let rows: [FilePreviewMarkdownTableLayoutRow]
  let cellTextWidth: CGFloat
  let cellHorizontalPadding: CGFloat
  let cellVerticalPadding: CGFloat
  let rowSizing: RowSizing

  var cellWidth: CGFloat {
    cellTextWidth + cellHorizontalPadding * 2
  }

  init(
    table: FilePreviewRenderedMarkdownTable,
    cellTextWidth: CGFloat = 220,
    cellHorizontalPadding: CGFloat = 9,
    cellVerticalPadding: CGFloat = 7
  ) {
    let columnCount = ([table.header.count] + table.body.map(\.count)).max() ?? 0
    self.columnCount = columnCount
    self.columnAlignments = (0..<columnCount).map { column in
      column < table.columnAlignments.count ? table.columnAlignments[column] : .leading
    }
    self.cellTextWidth = cellTextWidth
    self.cellHorizontalPadding = cellHorizontalPadding
    self.cellVerticalPadding = cellVerticalPadding
    self.rowSizing = .expandsToTallestWrappedCell
    self.rows =
      [
        FilePreviewMarkdownTableLayoutRow(
          cells: Self.padded(table.header, to: columnCount), isHeader: true)
      ]
      + table.body.map { row in
        FilePreviewMarkdownTableLayoutRow(cells: Self.padded(row, to: columnCount), isHeader: false)
      }
  }

  private static func padded(_ cells: [AttributedString], to columnCount: Int) -> [AttributedString]
  {
    guard cells.count < columnCount else {
      return cells
    }
    return cells + Array(repeating: AttributedString(), count: columnCount - cells.count)
  }
}

struct FilePreviewMarkdownTableLayoutRow: Equatable {
  let cells: [AttributedString]
  let isHeader: Bool
}

public enum FilePreviewRenderedMarkdownBlock: Equatable {
  case paragraph(AttributedString)
  case heading(level: Int, text: AttributedString)
  case unorderedList([FilePreviewRenderedMarkdownListItem])
  case orderedList(startIndex: Int, items: [FilePreviewRenderedMarkdownListItem])
  case blockQuote([FilePreviewRenderedMarkdownBlock])
  case codeBlock(language: String?, code: String)
  case thematicBreak
  case table(FilePreviewRenderedMarkdownTable)
  case html(String)
  case images([FilePreviewRenderedMarkdownImage])
  case footnote(id: String, text: AttributedString)
  case details(summary: String, blocks: [FilePreviewRenderedMarkdownBlock])

  public var plainText: String {
    switch self {
    case .paragraph(let text), .heading(_, let text):
      String(text.characters)
    case .html(let text):
      text
    case .images(let images):
      images.map(\.altText).joined(separator: " ")
    case .footnote(let id, let text):
      "\(id). \(String(text.characters))"
    case .details(let summary, let blocks):
      ([summary] + blocks.map(\.plainText)).joined(separator: "\n\n")
    case .unorderedList(let items):
      items.map(\.plainText).joined(separator: "\n")
    case .orderedList(_, let items):
      items.map(\.plainText).joined(separator: "\n")
    case .blockQuote(let blocks):
      blocks.map(\.plainText).joined(separator: "\n\n")
    case .codeBlock(_, let code):
      code
    case .thematicBreak:
      ""
    case .table(let table):
      table.plainText
    }
  }
}

extension FilePreviewRenderedMarkdownListItem {
  fileprivate var plainText: String {
    blocks.map(\.plainText).joined(separator: "\n\n")
  }
}

public struct FilePreviewRenderedMarkdownContent {
  public let blocks: [FilePreviewRenderedMarkdownBlock]
  /// Lowercased in-document link targets (heading slugs and `fn-<id>`) to top-level block indices.
  let anchorBlockIndices: [String: Int]

  @MainActor
  public init?(markdown: String, sourceLocation: LocalFileLocation? = nil) {
    self.init(markdown: markdown, source: sourceLocation.map(FilePreviewMarkdownSource.init(local:)))
  }

  @MainActor
  public init?(markdown: String, source: FilePreviewMarkdownSource?) {
    let linkResolver = FilePreviewMarkdownLinkResolver(
      source: source,
      footnoteIDs: FilePreviewMarkdownFootnotes.definedIDs(in: markdown))
    let parsed = FilePreviewMarkdownBlockParser.blocks(
      from: Array(Document(parsing: markdown).blockChildren), linkResolver: linkResolver)
    // Like GitHub, footnote definitions are listed at the end regardless of where they are written.
    let footnotes = parsed.filter(\.isFootnote)
    var blocks = parsed.filter { !$0.isFootnote }
    if !footnotes.isEmpty {
      blocks += [.thematicBreak] + footnotes
    }
    guard !blocks.isEmpty else {
      return nil
    }
    self.blocks = blocks
    self.anchorBlockIndices = FilePreviewMarkdownAnchors.blockIndices(for: blocks)
  }

  @MainActor
  public init?(markdown: String, sourceURL: URL?) {
    self.init(
      markdown: markdown, sourceLocation: FilePreviewMarkdownLinkResolver.location(from: sourceURL))
  }

  public var plainText: String {
    blocks.map(\.plainText)
      .filter { !$0.isEmpty }
      .joined(separator: "\n\n")
  }
}

@MainActor
final class FilePreviewRenderedMarkdownContentCache: ObservableObject {
  private struct Key: Hashable {
    let markdown: String
    let source: FilePreviewMarkdownSource?
    // Parsing bakes token colours into the attributed runs.
    let theme: ThemeDefinition
  }

  private struct Entry {
    let content: FilePreviewRenderedMarkdownContent?
  }

  private let limit: Int
  private let parse: (String, FilePreviewMarkdownSource?) -> FilePreviewRenderedMarkdownContent?
  private var entries: [Key: Entry] = [:]
  private var recentKeys: [Key] = []

  init(
    limit: Int = 6,
    parse: @escaping (String, FilePreviewMarkdownSource?) -> FilePreviewRenderedMarkdownContent? = {
      markdown, source in
      FilePreviewRenderedMarkdownContent(markdown: markdown, source: source)
    }
  ) {
    self.limit = max(1, limit)
    self.parse = parse
  }

  func content(
    for markdown: String,
    source: FilePreviewMarkdownSource? = nil
  ) -> FilePreviewRenderedMarkdownContent? {
    let key = Key(markdown: markdown, source: source, theme: ThemeState.shared.theme)
    if let entry = entries[key] {
      markRecent(key)
      return entry.content
    }

    let entry = Entry(content: parse(markdown, source))
    entries[key] = entry
    recentKeys.append(key)
    evictOverflow()
    return entry.content
  }

  func content(for markdown: String, sourceURL: URL?) -> FilePreviewRenderedMarkdownContent? {
    content(
      for: markdown,
      source: FilePreviewMarkdownLinkResolver.location(from: sourceURL).map(
        FilePreviewMarkdownSource.init(local:)))
  }

  private func markRecent(_ key: Key) {
    recentKeys.removeAll { $0 == key }
    recentKeys.append(key)
  }

  private func evictOverflow() {
    while recentKeys.count > limit {
      let evictedKey = recentKeys.removeFirst()
      entries[evictedKey] = nil
    }
  }
}

@MainActor
private enum FilePreviewMarkdownBlockParser {
  static func block(
    from block: BlockMarkup,
    linkResolver: FilePreviewMarkdownLinkResolver
  ) -> FilePreviewRenderedMarkdownBlock? {
    if let paragraph = block as? Paragraph {
      if let images = standaloneImages(in: paragraph, linkResolver: linkResolver) {
        return .images(images)
      }
      if let footnote = footnoteDefinition(from: paragraph, linkResolver: linkResolver) {
        return footnote
      }
      return .paragraph(
        FilePreviewMarkdownInlineRenderer.attributedString(
          from: Array(paragraph.inlineChildren),
          linkResolver: linkResolver))
    }

    if let heading = block as? Heading {
      return .heading(
        level: heading.level,
        text: FilePreviewMarkdownInlineRenderer.attributedString(
          from: Array(heading.inlineChildren),
          linkResolver: linkResolver)
      )
    }

    if let codeBlock = block as? CodeBlock {
      return .codeBlock(language: codeBlock.language, code: codeBlock.code)
    }

    if let blockQuote = block as? BlockQuote {
      return .blockQuote(
        blocks(from: Array(blockQuote.blockChildren), linkResolver: linkResolver))
    }

    if let unorderedList = block as? UnorderedList {
      return .unorderedList(
        Array(unorderedList.listItems).map { listItem(from: $0, linkResolver: linkResolver) })
    }

    if let orderedList = block as? OrderedList {
      return .orderedList(
        startIndex: Int(orderedList.startIndex),
        items: Array(orderedList.listItems).map {
          listItem(from: $0, linkResolver: linkResolver)
        }
      )
    }

    if block is ThematicBreak {
      return .thematicBreak
    }

    if let table = block as? Markdown.Table {
      return .table(markdownTable(from: table, linkResolver: linkResolver))
    }

    if let html = block as? HTMLBlock {
      return .html(html.rawHTML)
    }

    return nil
  }

  static func blocks(
    from children: [BlockMarkup],
    linkResolver: FilePreviewMarkdownLinkResolver
  ) -> [FilePreviewRenderedMarkdownBlock] {
    FilePreviewMarkdownDetails.grouping(
      children.compactMap { block(from: $0, linkResolver: linkResolver) })
  }

  /// A paragraph holding only images renders them as pictures; images mixed with text stay links.
  private static func standaloneImages(
    in paragraph: Paragraph,
    linkResolver: FilePreviewMarkdownLinkResolver
  ) -> [FilePreviewRenderedMarkdownImage]? {
    var images: [FilePreviewRenderedMarkdownImage] = []
    for inline in paragraph.inlineChildren {
      if let image = inline as? Markdown.Image {
        images.append(
          FilePreviewRenderedMarkdownImage(
            altText: image.plainText, url: linkResolver.url(for: image.source)))
      } else if inline is SoftBreak || inline is LineBreak
        || (inline as? Markdown.Text)?.string.allSatisfy(\.isWhitespace) == true
      {
        continue
      } else {
        return nil
      }
    }
    return images.isEmpty ? nil : images
  }

  private static func footnoteDefinition(
    from paragraph: Paragraph,
    linkResolver: FilePreviewMarkdownLinkResolver
  ) -> FilePreviewRenderedMarkdownBlock? {
    guard let definition = FilePreviewMarkdownFootnotes.definitionPrefix(in: paragraph.plainText)
    else {
      return nil
    }
    var text = FilePreviewMarkdownInlineRenderer.attributedString(
      from: Array(paragraph.inlineChildren),
      linkResolver: linkResolver.withoutFootnotes)
    text.characters.removeFirst(min(definition.length, text.characters.count))
    return .footnote(id: definition.id, text: text)
  }

  private static func listItem(
    from item: ListItem,
    linkResolver: FilePreviewMarkdownLinkResolver
  ) -> FilePreviewRenderedMarkdownListItem {
    FilePreviewRenderedMarkdownListItem(
      checkbox: checkbox(from: item.checkbox),
      blocks: blocks(from: Array(item.blockChildren), linkResolver: linkResolver)
    )
  }

  private static func checkbox(from checkbox: Checkbox?) -> FilePreviewRenderedMarkdownListItem
    .Checkbox?
  {
    switch checkbox {
    case .checked:
      return .checked
    case .unchecked:
      return .unchecked
    case nil:
      return nil
    }
  }

  private static func markdownTable(
    from table: Markdown.Table,
    linkResolver: FilePreviewMarkdownLinkResolver
  ) -> FilePreviewRenderedMarkdownTable {
    FilePreviewRenderedMarkdownTable(
      header: Array(table.head.cells).map { tableCell(from: $0, linkResolver: linkResolver) },
      body: Array(table.body.rows).map { row in
        Array(row.cells).map { tableCell(from: $0, linkResolver: linkResolver) }
      },
      columnAlignments: table.columnAlignments.map { alignment in
        switch alignment {
        case .center: .center
        case .right: .trailing
        case .left, nil: .leading
        }
      }
    )
  }

  private static func tableCell(
    from cell: Markdown.Table.Cell,
    linkResolver: FilePreviewMarkdownLinkResolver
  ) -> AttributedString {
    FilePreviewMarkdownInlineRenderer.attributedString(
      from: Array(cell.inlineChildren),
      linkResolver: linkResolver)
  }
}
