import Foundation
import IbudoCommands
import IbudoCore
import Markdown
import SwiftUI

/// The file a markdown document was loaded from, and whether that file is on this Mac's disk.
public struct FilePreviewMarkdownSource: Equatable, Hashable, Sendable {
  public let location: FilePreviewLocation
  public let isOnViewerDisk: Bool

  public init(location: FilePreviewLocation, isOnViewerDisk: Bool) {
    self.location = location
    self.isOnViewerDisk = isOnViewerDisk
  }

  public init(local: LocalFileLocation) {
    self.init(location: .local(local), isOnViewerDisk: true)
  }
}

/// Links and images that live on another host use this private scheme, never `file://`,
/// so nothing in the document can reach this Mac's disk.
enum FilePreviewMarkdownHostURL {
  static let scheme = "ibudo-host-file"
  private static let host = "p"

  static func url(forAbsolutePath path: String) -> URL? {
    var components = URLComponents()
    components.scheme = scheme
    components.host = host
    components.path = path
    return components.url
  }

  static func path(from url: URL) -> String? {
    guard url.scheme == scheme, url.host == host,
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.path.hasPrefix("/")
    else { return nil }
    return components.path
  }

  static func isHostURL(_ url: URL) -> Bool {
    url.scheme == scheme
  }
}

struct FilePreviewMarkdownLinkResolver: Equatable {
  private static let supportedWebSchemes = Set(["http", "https"])

  private let source: FilePreviewMarkdownSource?
  let footnoteIDs: Set<String>

  private var sourceLocation: LocalFileLocation? {
    source?.location.local
  }

  init(source: FilePreviewMarkdownSource?, footnoteIDs: Set<String> = []) {
    self.source = source
    self.footnoteIDs = footnoteIDs
  }

  init(sourceLocation: LocalFileLocation? = nil, footnoteIDs: Set<String> = []) {
    self.init(source: sourceLocation.map(FilePreviewMarkdownSource.init(local:)), footnoteIDs: footnoteIDs)
  }

  var withoutFootnotes: FilePreviewMarkdownLinkResolver {
    FilePreviewMarkdownLinkResolver(source: source)
  }

  init(sourceURL: URL?) {
    self.init(sourceLocation: Self.location(from: sourceURL))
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

  /// The lowercased target of an in-document `#fragment` link.
  static func documentAnchor(from url: URL) -> String? {
    guard url.scheme == nil, url.host == nil, url.path.isEmpty,
      let fragment = url.fragment(percentEncoded: false), !fragment.isEmpty
    else {
      return nil
    }
    return fragment.lowercased()
  }

  func url(for destination: String?) -> URL? {
    guard let destination = destination?.trimmingCharacters(in: .whitespacesAndNewlines),
      !destination.isEmpty
    else {
      return nil
    }

    if destination.hasPrefix("#") {
      return destination.count > 1 ? URL(string: destination) : nil
    }

    if let url = URL(string: destination), let scheme = url.scheme?.lowercased(),
      Self.supportedWebSchemes.contains(scheme)
    {
      return url
    }

    if let source, !source.isOnViewerDisk {
      return hostURL(for: destination, relativeTo: source)
    }

    if let url = URL(string: destination), let scheme = url.scheme?.lowercased() {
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

  private func hostURL(for destination: String, relativeTo source: FilePreviewMarkdownSource)
    -> URL?
  {
    FilePreviewHostPath.resolve(destination, relativeTo: source.location)
      .flatMap { FilePreviewMarkdownHostURL.url(forAbsolutePath: $0.path) }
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
  static let openRemoteSiblingActionID: ActionID = "file_preview.open_remote_sibling"

  static func filePreviewRequest(
    for url: URL,
    sourceLocation: LocalFileLocation?
  ) -> ActionRequest? {
    filePreviewRequest(
      for: url, source: sourceLocation.map(FilePreviewMarkdownSource.init(local:)), paneID: nil)
  }

  static func filePreviewRequest(
    for url: URL,
    source: FilePreviewMarkdownSource?,
    paneID: String?
  ) -> ActionRequest? {
    if FilePreviewMarkdownHostURL.isHostURL(url) {
      return hostRequest(for: url, source: source, paneID: paneID)
    }
    // A document on another host never opens a path on this Mac.
    guard source?.isOnViewerDisk ?? true else {
      return nil
    }
    let sourceLocation = source?.location.local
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

  private static func hostRequest(
    for url: URL, source: FilePreviewMarkdownSource?, paneID: String?
  ) -> ActionRequest? {
    guard let source, !source.isOnViewerDisk,
      let path = FilePreviewMarkdownHostURL.path(from: url),
      let target = FilePreviewHostPath.resolve(path, relativeTo: source.location)
    else { return nil }
    switch target {
    case .remote(let location):
      guard let paneID else { return nil }
      return ActionRequest(
        id: openRemoteSiblingActionID,
        payload: ["pane_id": .string(paneID), "path": .string(location.path)])
    case .local(let location):
      var payload: [String: ActionPayload] = ["path": .string(location.path)]
      if let rootPath = location.rootPath {
        payload["root_path"] = .string(rootPath)
      }
      return ActionRequest(id: "file_preview.open", payload: payload)
    }
  }
}

@MainActor
enum FilePreviewMarkdownInlineRenderer {
  static func attributedString(
    from inlines: [InlineMarkup],
    linkResolver: FilePreviewMarkdownLinkResolver = FilePreviewMarkdownLinkResolver()
  ) -> AttributedString {
    var result = AttributedString()
    // cmark splits text at brackets, so footnote references can span adjacent text nodes.
    var pendingText = ""
    for inline in inlines {
      if let text = inline as? Markdown.Text {
        pendingText += text.string
        continue
      }
      result.append(plainText(pendingText, linkResolver: linkResolver))
      pendingText = ""
      result.append(attributedString(from: inline, linkResolver: linkResolver))
    }
    result.append(plainText(pendingText, linkResolver: linkResolver))
    return result
  }

  private static func plainText(
    _ string: String,
    linkResolver: FilePreviewMarkdownLinkResolver
  ) -> AttributedString {
    var result = AttributedString()
    var remainder = string[...]
    if !linkResolver.footnoteIDs.isEmpty {
      for match in string.matches(of: /\[\^([^\]\s]+)\]/)
      where linkResolver.footnoteIDs.contains(String(match.1)) {
        result.append(styledText(String(remainder[..<match.range.lowerBound])))
        result.append(footnoteReference(id: String(match.1)))
        remainder = remainder[match.range.upperBound...]
      }
    }
    result.append(styledText(String(remainder)))
    return result
  }

  private static func styledText(_ string: String) -> AttributedString {
    var value = AttributedString(string)
    value.foregroundColor = AppChromeStyle.primaryText
    return value
  }

  private static func footnoteReference(id: String) -> AttributedString {
    var value = AttributedString(id)
    value.link = URL(string: "#\(FilePreviewMarkdownFootnotes.anchor(forID: id))")
    value.foregroundColor = IbudoTheme.accent
    value.font = IbudoTheme.swiftUIFont(size: 10, weight: .semibold)
    value.baselineOffset = 5
    return value
  }

  private static func attributedString(
    from inline: InlineMarkup,
    linkResolver: FilePreviewMarkdownLinkResolver
  ) -> AttributedString {
    if let text = inline as? Markdown.Text {
      return plainText(text.string, linkResolver: linkResolver)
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
