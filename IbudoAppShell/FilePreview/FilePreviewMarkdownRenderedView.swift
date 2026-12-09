import Foundation
import IbudoCommands
import IbudoCore
import SwiftUI

public struct FilePreviewMarkdownRenderedView<Fallback: View>: View {
  public let markdown: String
  public let source: FilePreviewMarkdownSource?
  private let paneID: String?
  private let fallback: Fallback
  private let dispatchRequest: ((ActionRequest) -> ActionDispatchResult)?
  @StateObject private var contentCache: FilePreviewRenderedMarkdownContentCache

  public init(
    markdown: String,
    source: FilePreviewMarkdownSource? = nil,
    paneID: String? = nil,
    dispatch: ((ActionRequest) -> ActionDispatchResult)? = nil,
    @ViewBuilder fallback: () -> Fallback
  ) {
    self.markdown = markdown
    self.source = source
    self.paneID = paneID
    self.fallback = fallback()
    self.dispatchRequest = dispatch
    self._contentCache = StateObject(wrappedValue: FilePreviewRenderedMarkdownContentCache())
  }

  public init(markdown: String, sourceURL: URL?, @ViewBuilder fallback: () -> Fallback) {
    self.init(
      markdown: markdown,
      source: FilePreviewMarkdownLinkResolver.location(from: sourceURL).map(
        FilePreviewMarkdownSource.init(local:)),
      fallback: fallback)
  }

  public var body: some View {
    if let content = contentCache.content(for: markdown, source: source) {
      FilePreviewMarkdownDocumentView(
        content: content,
        source: source,
        paneID: paneID,
        dispatchRequest: dispatchRequest)
    } else {
      fallback
    }
  }
}

private struct FilePreviewMarkdownDocumentView: View {
  let content: FilePreviewRenderedMarkdownContent
  let source: FilePreviewMarkdownSource?
  let paneID: String?
  let dispatchRequest: ((ActionRequest) -> ActionDispatchResult)?

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        // Top-level ids are distinct from nested list/quote ids so anchor links scroll to them.
        LazyVStack(alignment: .leading, spacing: 13) {
          ForEach(content.blocks.indices.map(FilePreviewMarkdownBlockID.init), id: \.self) { id in
            FilePreviewMarkdownBlockView(block: content.blocks[id.index])
          }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .environment(
        \.openURL,
        OpenURLAction { url in
          open(url, proxy: proxy)
        })
    }
  }

  private func open(_ url: URL, proxy: ScrollViewProxy) -> OpenURLAction.Result {
    if let anchor = FilePreviewMarkdownLinkResolver.documentAnchor(from: url) {
      if let index = content.anchorBlockIndices[anchor] {
        proxy.scrollTo(FilePreviewMarkdownBlockID(index: index), anchor: .top)
      }
      return .handled
    }

    if let request = FilePreviewMarkdownLinkActivation.filePreviewRequest(
      for: url,
      source: source,
      paneID: paneID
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

private struct FilePreviewMarkdownBlockID: Hashable {
  let index: Int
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
    case .heading(let level, let text):
      markdownText(text, font: headingFont(level: level))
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
    case .images(let images):
      FilePreviewMarkdownImagesView(images: images)
    case .footnote(let id, let text):
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text("\(id).")
          .font(IbudoTheme.swiftUIFont(size: 12, weight: .semibold))
          .foregroundStyle(AppChromeStyle.secondaryText)
        markdownText(text, font: IbudoTheme.swiftUIFont(size: 12))
      }
    case .details(let summary, let blocks):
      FilePreviewMarkdownDetailsView(summary: summary, blocks: blocks)
    }
  }

  private func markdownText(_ text: AttributedString, font: Font = markdownBodyFont) -> some View {
    Text(text)
      .font(font)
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
        .font(IbudoTheme.iconFont(size: 13, weight: .medium))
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
      ForEach(Array(row.cells.enumerated()), id: \.offset) { column, cell in
        let alignment = tableLayout.columnAlignments[column]
        Text(cell)
          .font(IbudoTheme.swiftUIFont(size: 12, weight: row.isHeader ? .semibold : .regular))
          .lineLimit(nil)
          .multilineTextAlignment(alignment.textAlignment)
          .frame(width: tableLayout.cellTextWidth, alignment: alignment.frameAlignment)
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

extension FilePreviewMarkdownColumnAlignment {
  fileprivate var textAlignment: TextAlignment {
    switch self {
    case .leading: .leading
    case .center: .center
    case .trailing: .trailing
    }
  }

  fileprivate var frameAlignment: Alignment {
    switch self {
    case .leading: .topLeading
    case .center: .top
    case .trailing: .topTrailing
    }
  }
}

private struct FilePreviewMarkdownDetailsView: View {
  let summary: String
  let blocks: [FilePreviewRenderedMarkdownBlock]
  @State private var isExpanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button {
        isExpanded.toggle()
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "chevron.right")
            .font(IbudoTheme.iconFont(size: 10, weight: .semibold))
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
            .foregroundStyle(AppChromeStyle.secondaryText)
          Text(summary)
            .font(markdownBodyFont)
            .foregroundStyle(AppChromeStyle.primaryText)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if isExpanded {
        FilePreviewMarkdownBlocksView(blocks: blocks)
          .padding(.leading, 16)
      }
    }
  }
}

@MainActor private var markdownBodyFont: Font {
  IbudoTheme.swiftUIFont(size: 13)
}

@MainActor private var markdownCodeFont: Font {
  IbudoTheme.swiftUICodeFont(offset: -1)
}
