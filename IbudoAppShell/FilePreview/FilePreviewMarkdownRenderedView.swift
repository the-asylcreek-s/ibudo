import Foundation
import IbudoCommands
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

public struct FilePreviewRenderedMarkdownTable: Equatable {
  public let header: [AttributedString]
  public let body: [[AttributedString]]

  public init(header: [AttributedString], body: [[AttributedString]]) {
    self.header = header
    self.body = body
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

  public var plainText: String {
    switch self {
    case .paragraph(let text), .heading(_, let text):
      String(text.characters)
    case .html(let text):
      text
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

  public init?(markdown: String, sourceLocation: LocalFileLocation? = nil) {
    let document = Document(parsing: markdown)
    let linkResolver = FilePreviewMarkdownLinkResolver(sourceLocation: sourceLocation)
    let blocks = document.children.compactMap { child -> FilePreviewRenderedMarkdownBlock? in
      guard let block = child as? BlockMarkup else {
        return nil
      }
      return FilePreviewMarkdownBlockParser.block(from: block, linkResolver: linkResolver)
    }
    guard !blocks.isEmpty else {
      return nil
    }
    self.blocks = blocks
  }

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

final class FilePreviewRenderedMarkdownContentCache: ObservableObject {
  private struct Key: Hashable {
    let markdown: String
    let sourceLocation: LocalFileLocation?
  }

  private struct Entry {
    let content: FilePreviewRenderedMarkdownContent?
  }

  private let limit: Int
  private let parse: (String, LocalFileLocation?) -> FilePreviewRenderedMarkdownContent?
  private var entries: [Key: Entry] = [:]
  private var recentKeys: [Key] = []

  init(
    limit: Int = 6,
    parse: @escaping (String, LocalFileLocation?) -> FilePreviewRenderedMarkdownContent? = {
      markdown, sourceLocation in
      FilePreviewRenderedMarkdownContent(markdown: markdown, sourceLocation: sourceLocation)
    }
  ) {
    self.limit = max(1, limit)
    self.parse = parse
  }

  func content(
    for markdown: String,
    sourceLocation: LocalFileLocation? = nil
  ) -> FilePreviewRenderedMarkdownContent? {
    let key = Key(markdown: markdown, sourceLocation: sourceLocation)
    if let entry = entries[key] {
      markRecent(key)
      return entry.content
    }

    let entry = Entry(content: parse(markdown, sourceLocation))
    entries[key] = entry
    recentKeys.append(key)
    evictOverflow()
    return entry.content
  }

  func content(for markdown: String, sourceURL: URL?) -> FilePreviewRenderedMarkdownContent? {
    content(
      for: markdown, sourceLocation: FilePreviewMarkdownLinkResolver.location(from: sourceURL))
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

private enum FilePreviewMarkdownBlockParser {
  static func block(
    from block: BlockMarkup,
    linkResolver: FilePreviewMarkdownLinkResolver
  ) -> FilePreviewRenderedMarkdownBlock? {
    if let paragraph = block as? Paragraph {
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

  private static func blocks(
    from children: [BlockMarkup],
    linkResolver: FilePreviewMarkdownLinkResolver
  ) -> [FilePreviewRenderedMarkdownBlock] {
    children.compactMap { block(from: $0, linkResolver: linkResolver) }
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

struct FilePreviewMarkdownLinkResolver: Equatable {
  private static let supportedWebSchemes = Set(["http", "https"])

  private let sourceLocation: LocalFileLocation?

  init(sourceLocation: LocalFileLocation? = nil) {
    self.sourceLocation = sourceLocation
  }

  init(sourceURL: URL?) {
    self.sourceLocation = Self.location(from: sourceURL)
  }

  static func location(from sourceURL: URL?) -> LocalFileLocation? {
    guard let sourceURL, sourceURL.isFileURL else {
      return nil
    }
    return try? LocalFileLocation(path: sourceURL.standardizedFileURL.path)
  }

  static func isWebURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased() else {
      return false
    }
    return supportedWebSchemes.contains(scheme)
  }

  func url(for destination: String?) -> URL? {
    guard let destination = destination?.trimmingCharacters(in: .whitespacesAndNewlines),
      !destination.isEmpty
    else {
      return nil
    }

    if let url = URL(string: destination), let scheme = url.scheme?.lowercased() {
      if Self.supportedWebSchemes.contains(scheme) {
        return url
      }
      if scheme == "file" {
        return fileURL(forAbsolutePath: url.standardizedFileURL.path)
      }
      return nil
    }

    guard !Self.hasSchemePrefix(destination) else {
      return nil
    }

    return relativeFileURL(for: destination)
  }

  private func relativeFileURL(for destination: String) -> URL? {
    guard !destination.hasPrefix("//") else {
      return nil
    }

    guard let relativeComponents = URLComponents(string: destination),
      relativeComponents.scheme == nil,
      relativeComponents.host == nil,
      !relativeComponents.path.isEmpty
    else {
      return nil
    }

    if relativeComponents.path.hasPrefix("/") {
      return fileURL(forAbsolutePath: relativeComponents.path)
    }

    guard let sourceLocation else {
      return nil
    }

    let baseURL = URL(fileURLWithPath: sourceLocation.path).deletingLastPathComponent()
    let path = URL(
      fileURLWithPath: relativeComponents.path,
      relativeTo: baseURL
    ).standardizedFileURL.path

    return fileURL(forAbsolutePath: path)
  }

  private func fileURL(forAbsolutePath path: String) -> URL? {
    guard let location = try? LocalFileLocation(path: path, rootPath: sourceLocation?.rootPath)
    else {
      return nil
    }
    return URL(fileURLWithPath: location.path).standardizedFileURL
  }

  private static func hasSchemePrefix(_ destination: String) -> Bool {
    guard let colonIndex = destination.firstIndex(of: ":") else {
      return false
    }

    if let slashIndex = destination.firstIndex(of: "/"), slashIndex < colonIndex {
      return false
    }

    let scheme = destination[..<colonIndex]
    guard let first = scheme.first, first.isLetter else {
      return false
    }

    return scheme.allSatisfy { character in
      character.isLetter || character.isNumber || character == "+" || character == "-"
        || character == "."
    }
  }
}

enum FilePreviewMarkdownLinkActivation {
  static func filePreviewRequest(
    for url: URL,
    sourceLocation: LocalFileLocation?
  ) -> ActionRequest? {
    guard url.isFileURL else {
      return nil
    }

    guard
      let location = try? LocalFileLocation(
        path: url.standardizedFileURL.path,
        rootPath: sourceLocation?.rootPath
      )
    else {
      return nil
    }

    var payload: [String: ActionPayload] = ["path": .string(location.path)]
    if let rootPath = location.rootPath {
      payload["root_path"] = .string(rootPath)
    }

    return ActionRequest(id: "file_preview.open", payload: payload)
  }
}

enum FilePreviewMarkdownInlineRenderer {
  static func attributedString(
    from inlines: [InlineMarkup],
    linkResolver: FilePreviewMarkdownLinkResolver = FilePreviewMarkdownLinkResolver()
  ) -> AttributedString {
    var result = AttributedString()
    for inline in inlines {
      result.append(attributedString(from: inline, linkResolver: linkResolver))
    }
    return result
  }

  private static func attributedString(
    from inline: InlineMarkup,
    linkResolver: FilePreviewMarkdownLinkResolver
  ) -> AttributedString {
    if let text = inline as? Markdown.Text {
      var value = AttributedString(text.string)
      value.foregroundColor = AppChromeStyle.primaryText
      return value
    }

    if inline is SoftBreak || inline is LineBreak {
      return AttributedString("\n")
    }

    if let emphasis = inline as? Emphasis {
      return styled(children: Array(emphasis.inlineChildren), linkResolver: linkResolver) { value in
        value.inlinePresentationIntent = .emphasized
      }
    }

    if let strong = inline as? Strong {
      return styled(children: Array(strong.inlineChildren), linkResolver: linkResolver) { value in
        value.inlinePresentationIntent = .stronglyEmphasized
      }
    }

    if let strikethrough = inline as? Strikethrough {
      return styled(children: Array(strikethrough.inlineChildren), linkResolver: linkResolver) {
        value in
        value.inlinePresentationIntent = .strikethrough
      }
    }

    if let inlineCode = inline as? InlineCode {
      var value = AttributedString(inlineCode.code)
      value.inlinePresentationIntent = .code
      value.font = markdownCodeFont
      value.foregroundColor = IbudoTheme.foreground
      value.backgroundColor = AppChromeStyle.unavailableFill
      return value
    }

    if let link = inline as? Markdown.Link {
      var value = attributedString(from: Array(link.inlineChildren), linkResolver: linkResolver)
      if let url = linkResolver.url(for: link.destination) {
        value.link = url
        value.foregroundColor = IbudoTheme.accent
        value.underlineStyle = .single
      }
      return value
    }

    if let image = inline as? Markdown.Image {
      let label = image.plainText.isEmpty ? (image.source ?? "image") : image.plainText
      var value = AttributedString(label)
      if let url = linkResolver.url(for: image.source) {
        value.link = url
        value.foregroundColor = IbudoTheme.accent
        value.underlineStyle = .single
      }
      return value
    }

    if let html = inline as? InlineHTML {
      return AttributedString(html.rawHTML)
    }

    return AttributedString(inline.plainText)
  }

  private static func styled(
    children: [InlineMarkup],
    linkResolver: FilePreviewMarkdownLinkResolver,
    transform: (inout AttributedString) -> Void
  ) -> AttributedString {
    var value = attributedString(from: children, linkResolver: linkResolver)
    transform(&value)
    return value
  }
}

public struct FilePreviewMarkdownRenderedView<Fallback: View>: View {
  public let markdown: String
  public let sourceLocation: LocalFileLocation?
  private let fallback: Fallback
  private let dispatchRequest: ((ActionRequest) -> ActionDispatchResult)?
  @StateObject private var contentCache: FilePreviewRenderedMarkdownContentCache

  public init(
    markdown: String,
    sourceLocation: LocalFileLocation? = nil,
    dispatch: ((ActionRequest) -> ActionDispatchResult)? = nil,
    @ViewBuilder fallback: () -> Fallback
  ) {
    self.markdown = markdown
    self.sourceLocation = sourceLocation
    self.fallback = fallback()
    self.dispatchRequest = dispatch
    self._contentCache = StateObject(wrappedValue: FilePreviewRenderedMarkdownContentCache())
  }

  public init(markdown: String, sourceURL: URL?, @ViewBuilder fallback: () -> Fallback) {
    self.init(
      markdown: markdown,
      sourceLocation: FilePreviewMarkdownLinkResolver.location(from: sourceURL),
      fallback: fallback)
  }

  public var body: some View {
    if let content = contentCache.content(for: markdown, sourceLocation: sourceLocation) {
      FilePreviewMarkdownDocumentView(
        content: content,
        sourceLocation: sourceLocation,
        dispatchRequest: dispatchRequest)
    } else {
      fallback
    }
  }
}

private struct FilePreviewMarkdownDocumentView: View {
  let content: FilePreviewRenderedMarkdownContent
  let sourceLocation: LocalFileLocation?
  let dispatchRequest: ((ActionRequest) -> ActionDispatchResult)?

  var body: some View {
    ScrollView {
      FilePreviewMarkdownBlocksView(blocks: content.blocks)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .textSelection(.enabled)
    .environment(
      \.openURL,
      OpenURLAction { url in
        open(url)
      })
  }

  private func open(_ url: URL) -> OpenURLAction.Result {
    if let request = FilePreviewMarkdownLinkActivation.filePreviewRequest(
      for: url,
      sourceLocation: sourceLocation
    ) {
      guard let dispatchRequest else {
        return .discarded
      }
      _ = dispatchRequest(request)
      return .handled
    }

    guard FilePreviewMarkdownLinkResolver.isWebURL(url) else {
      return .discarded
    }

    return .systemAction(url)
  }
}

private struct FilePreviewMarkdownBlocksView: View {
  let blocks: [FilePreviewRenderedMarkdownBlock]

  var body: some View {
    LazyVStack(alignment: .leading, spacing: 13) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
        FilePreviewMarkdownBlockView(block: block)
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }
}

private struct FilePreviewMarkdownBlockView: View {
  let block: FilePreviewRenderedMarkdownBlock

  var body: some View {
    switch block {
    case .paragraph(let text):
      markdownText(text)
        .font(markdownBodyFont)
    case .heading(let level, let text):
      markdownText(text)
        .font(headingFont(level: level))
        .padding(.top, level <= 2 ? 6 : 2)
        .padding(.bottom, level <= 2 ? 2 : 0)
    case .unorderedList(let items):
      FilePreviewMarkdownListView(items: items, ordered: false, startIndex: 1)
    case .orderedList(let startIndex, let items):
      FilePreviewMarkdownListView(items: items, ordered: true, startIndex: startIndex)
    case .blockQuote(let blocks):
      HStack(alignment: .top, spacing: 10) {
        Rectangle()
          .fill(IbudoTheme.accent.opacity(0.72))
          .frame(width: 2)
        FilePreviewMarkdownBlocksView(blocks: blocks)
      }
      .padding(.vertical, 2)
    case .codeBlock(let language, let code):
      FilePreviewMarkdownCodeBlockView(language: language, code: code)
    case .thematicBreak:
      Rectangle()
        .fill(AppChromeStyle.separator)
        .frame(height: 1)
        .padding(.vertical, 6)
    case .table(let table):
      FilePreviewMarkdownTableView(table: table)
    case .html(let text):
      markdownText(AttributedString(text))
        .font(markdownBodyFont)
    }
  }

  private func markdownText(_ text: AttributedString) -> some View {
    Text(text)
      .font(markdownBodyFont)
      .foregroundStyle(AppChromeStyle.primaryText)
      .lineSpacing(4)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func headingFont(level: Int) -> Font {
    switch level {
    case 1:
      return IbudoTheme.swiftUIFont(size: 21, weight: .semibold)
    case 2:
      return IbudoTheme.swiftUIFont(size: 18, weight: .semibold)
    case 3:
      return IbudoTheme.swiftUIFont(size: 16, weight: .semibold)
    default:
      return IbudoTheme.swiftUIFont(size: 14, weight: .semibold)
    }
  }
}

private struct FilePreviewMarkdownListView: View {
  let items: [FilePreviewRenderedMarkdownListItem]
  let ordered: Bool
  let startIndex: Int

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(items.enumerated()), id: \.offset) { index, item in
        HStack(alignment: .top, spacing: 9) {
          marker(for: item, index: index)
            .frame(width: 26, alignment: .trailing)
          FilePreviewMarkdownBlocksView(blocks: item.blocks)
        }
      }
    }
  }

  @ViewBuilder
  private func marker(for item: FilePreviewRenderedMarkdownListItem, index: Int) -> some View {
    if let checkbox = item.checkbox {
      Image(systemName: checkbox == .checked ? "checkmark.square.fill" : "square")
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(checkbox == .checked ? IbudoTheme.accent : AppChromeStyle.secondaryText)
    } else {
      Text(ordered ? "\(startIndex + index)." : "•")
        .font(markdownBodyFont)
        .foregroundStyle(AppChromeStyle.secondaryText)
    }
  }
}

private struct FilePreviewMarkdownCodeBlockView: View {
  let language: String?
  let code: String

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let language, !language.isEmpty {
        Text(language)
          .font(AppChromeStyle.labelFont(size: 11, weight: .medium))
          .foregroundStyle(AppChromeStyle.secondaryText)
      }
      ScrollView(.horizontal, showsIndicators: true) {
        Text(code)
          .font(markdownCodeFont)
          .foregroundStyle(AppChromeStyle.primaryText)
          .lineSpacing(4)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(12)
    .background(AppChromeStyle.regionRaisedFill)
    .overlay(
      RoundedRectangle(cornerRadius: 6)
        .stroke(AppChromeStyle.separator, lineWidth: 1)
    )
    .clipShape(RoundedRectangle(cornerRadius: 6))
  }
}

private struct FilePreviewMarkdownTableView: View {
  private let tableLayout: FilePreviewMarkdownTableLayout

  init(table: FilePreviewRenderedMarkdownTable) {
    self.tableLayout = FilePreviewMarkdownTableLayout(table: table)
  }

  var body: some View {
    ScrollView(.horizontal, showsIndicators: true) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(tableLayout.rows.enumerated()), id: \.offset) { _, row in
          FilePreviewMarkdownTableRowView(row: row, tableLayout: tableLayout)
        }
      }
      .overlay(
        RoundedRectangle(cornerRadius: 6)
          .stroke(AppChromeStyle.separator, lineWidth: 1)
      )
      .clipShape(RoundedRectangle(cornerRadius: 6))
    }
  }
}

private struct FilePreviewMarkdownTableRowView: View {
  let row: FilePreviewMarkdownTableLayoutRow
  let tableLayout: FilePreviewMarkdownTableLayout

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      ForEach(Array(row.cells.enumerated()), id: \.offset) { _, cell in
        Text(cell)
          .font(IbudoTheme.swiftUIFont(size: 12, weight: row.isHeader ? .semibold : .regular))
          .lineLimit(nil)
          .multilineTextAlignment(.leading)
          .frame(width: tableLayout.cellTextWidth, alignment: .topLeading)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, tableLayout.cellHorizontalPadding)
          .padding(.vertical, tableLayout.cellVerticalPadding)
      }
    }
    .background(row.isHeader ? AppChromeStyle.selectedTabFill : Color.clear)
    .overlay(alignment: .topLeading) {
      FilePreviewMarkdownTableColumnSeparators(
        columnCount: row.cells.count,
        cellWidth: tableLayout.cellWidth
      )
    }
    .overlay(alignment: .bottom) {
      Rectangle()
        .fill(AppChromeStyle.separator)
        .frame(height: 1)
    }
  }
}

private struct FilePreviewMarkdownTableColumnSeparators: View {
  let columnCount: Int
  let cellWidth: CGFloat

  var body: some View {
    HStack(spacing: 0) {
      ForEach(0..<columnCount, id: \.self) { _ in
        Color.clear
          .frame(width: cellWidth)
          .overlay(alignment: .trailing) {
            Rectangle()
              .fill(AppChromeStyle.separator)
              .frame(width: 1)
          }
      }
    }
    .allowsHitTesting(false)
  }
}

private var markdownBodyFont: Font {
  IbudoTheme.swiftUIFont(size: 13)
}

private var markdownCodeFont: Font {
  IbudoTheme.swiftUIFont(size: 12)
}
