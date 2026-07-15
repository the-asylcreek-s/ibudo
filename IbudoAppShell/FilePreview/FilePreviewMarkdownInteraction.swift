import Foundation
import IbudoCommands
import IbudoCore
import Markdown
import SwiftUI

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
      value.font = inlineCodeFont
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

  private static var inlineCodeFont: Font {
    IbudoTheme.swiftUIFont(size: 12)
  }
}
