import Foundation

extension FilePreviewRenderedMarkdownBlock {
  var isFootnote: Bool {
    if case .footnote = self {
      return true
    }
    return false
  }
}

/// GitHub-style footnotes; swift-markdown leaves `[^id]` syntax as plain text.
enum FilePreviewMarkdownFootnotes {
  static func definedIDs(in markdown: String) -> Set<String> {
    Set(
      markdown.split(separator: "\n").compactMap { line in
        definitionPrefix(in: String(line))?.id
      })
  }

  /// The `[^id]:` prefix of a footnote definition and its length in characters.
  static func definitionPrefix(in text: String) -> (id: String, length: Int)? {
    guard let match = text.prefixMatch(of: /\[\^([^\]\s]+)\]:[ \t]*/) else {
      return nil
    }
    return (String(match.1), text[match.range].count)
  }

  static func anchor(forID id: String) -> String {
    "fn-\(id)".lowercased()
  }
}

enum FilePreviewMarkdownAnchors {
  static func blockIndices(for blocks: [FilePreviewRenderedMarkdownBlock]) -> [String: Int] {
    var indices: [String: Int] = [:]
    var headingSlugCounts: [String: Int] = [:]
    for (index, block) in blocks.enumerated() {
      let anchor: String
      switch block {
      case .heading(_, let text):
        let slug = slug(String(text.characters))
        let duplicateCount = headingSlugCounts[slug, default: 0]
        headingSlugCounts[slug] = duplicateCount + 1
        anchor = duplicateCount == 0 ? slug : "\(slug)-\(duplicateCount)"
      case .footnote(let id, _):
        anchor = FilePreviewMarkdownFootnotes.anchor(forID: id)
      default:
        continue
      }
      if indices[anchor] == nil {
        indices[anchor] = index
      }
    }
    return indices
  }

  /// GitHub's heading id rule: lowercase, drop punctuation, spaces become hyphens.
  static func slug(_ title: String) -> String {
    String(
      title.lowercased().compactMap { character -> Character? in
        if character == " " {
          return "-"
        }
        return character.isLetter || character.isNumber || character == "-" || character == "_"
          ? character : nil
      })
  }
}

/// `<details>` is the one raw-HTML construct rendered natively; other HTML stays literal.
enum FilePreviewMarkdownDetails {
  /// Folds `<details>` HTML and the Markdown blocks up to its `</details>` into one block.
  static func grouping(_ blocks: [FilePreviewRenderedMarkdownBlock])
    -> [FilePreviewRenderedMarkdownBlock]
  {
    var result: [FilePreviewRenderedMarkdownBlock] = []
    var index = blocks.startIndex
    while index < blocks.endIndex {
      guard case .html(let html) = blocks[index], let opening = opening(in: html) else {
        result.append(blocks[index])
        index += 1
        continue
      }
      index += 1
      var body = textBlocks(opening.body)
      if !opening.isClosed {
        while index < blocks.endIndex {
          let block = blocks[index]
          index += 1
          if case .html(let html) = block, let closingBody = closingBody(in: html) {
            body += textBlocks(closingBody)
            break
          }
          body.append(block)
        }
      }
      result.append(.details(summary: opening.summary, blocks: body))
    }
    return result
  }

  private static func opening(in html: String) -> (summary: String, body: String, isClosed: Bool)? {
    guard let open = html.firstMatch(of: /<details[^>]*>/.ignoresCase()) else {
      return nil
    }
    var rest = html[open.range.upperBound...]
    var summary = ""
    if let match = rest.firstMatch(
      of: /<summary[^>]*>(.*?)<\/summary>/.ignoresCase().dotMatchesNewlines())
    {
      summary = strippingTags(String(match.1))
      rest = rest[match.range.upperBound...]
    }
    if summary.isEmpty {
      summary = "Details"
    }
    if let close = rest.firstMatch(of: /<\/details>/.ignoresCase()) {
      return (summary, String(rest[..<close.range.lowerBound]), true)
    }
    return (summary, String(rest), false)
  }

  private static func closingBody(in html: String) -> String? {
    guard let close = html.firstMatch(of: /<\/details>/.ignoresCase()) else {
      return nil
    }
    return String(html[..<close.range.lowerBound])
  }

  private static func textBlocks(_ html: String) -> [FilePreviewRenderedMarkdownBlock] {
    let text = strippingTags(html)
    return text.isEmpty ? [] : [.paragraph(AttributedString(text))]
  }

  private static func strippingTags(_ html: String) -> String {
    html.replacing(/<[^>]+>/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
