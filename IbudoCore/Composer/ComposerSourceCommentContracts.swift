import Foundation

public struct ComposerSourceCommentID: Equatable, Hashable, Sendable {
  private let value: String

  public var rawValue: String {
    value
  }

  public init(_ value: String) {
    self.value = value
  }
}

public enum ComposerSourceLineRangeValidationError: Error, Equatable, Sendable {
  case invalidStartLine
  case invalidEndLine
  case descendingRange
}

public struct ComposerSourceLineRange: Equatable, Hashable, Sendable {
  public let startLine: Int
  public let endLine: Int

  public init(startLine: Int, endLine: Int) throws {
    guard startLine > 0 else {
      throw ComposerSourceLineRangeValidationError.invalidStartLine
    }
    guard endLine > 0 else {
      throw ComposerSourceLineRangeValidationError.invalidEndLine
    }
    guard startLine <= endLine else {
      throw ComposerSourceLineRangeValidationError.descendingRange
    }

    self.startLine = startLine
    self.endLine = endLine
  }

  public var label: String {
    if startLine == endLine {
      return "L\(startLine)"
    }

    return "L\(startLine)-L\(endLine)"
  }
}

public enum ComposerSourceCommentValidationError: Error, Equatable, Sendable {
  case emptyCommentText
}

public struct ComposerSourceComment: Equatable, Sendable {
  public static let selectedTextUTF8ByteLimit = 65_536

  public let id: ComposerSourceCommentID
  public let location: LocalFileLocation
  public let lineRange: ComposerSourceLineRange
  public let selectedText: String
  public let selectedTextWasTruncated: Bool
  public let commentText: String

  public init(
    id: ComposerSourceCommentID,
    location: LocalFileLocation,
    lineRange: ComposerSourceLineRange,
    selectedText: String,
    commentText: String
  ) throws {
    let validatedCommentText = try Self.validatedCommentText(commentText)
    let selectedTextCapture = Self.captureSelectedText(selectedText)

    self.init(
      id: id,
      location: location,
      lineRange: lineRange,
      selectedText: selectedTextCapture.text,
      selectedTextWasTruncated: selectedTextCapture.wasTruncated,
      commentText: validatedCommentText
    )
  }

  public func updatingCommentText(_ commentText: String) throws -> ComposerSourceComment {
    ComposerSourceComment(
      id: id,
      location: location,
      lineRange: lineRange,
      selectedText: selectedText,
      selectedTextWasTruncated: selectedTextWasTruncated,
      commentText: try Self.validatedCommentText(commentText)
    )
  }

  private init(
    id: ComposerSourceCommentID,
    location: LocalFileLocation,
    lineRange: ComposerSourceLineRange,
    selectedText: String,
    selectedTextWasTruncated: Bool,
    commentText: String
  ) {
    self.id = id
    self.location = location
    self.lineRange = lineRange
    self.selectedText = selectedText
    self.selectedTextWasTruncated = selectedTextWasTruncated
    self.commentText = commentText
  }

  public var displayPath: String {
    Self.displayPath(for: location)
  }

  public static func displayPath(for location: LocalFileLocation) -> String {
    guard let rootPath = location.rootPath,
      rootPath == "/" || location.path == rootPath || location.path.hasPrefix(rootPath + "/")
    else {
      return location.path
    }

    guard location.path != rootPath else {
      return location.path
    }

    let relativePath =
      rootPath == "/"
      ? String(location.path.dropFirst())
      : String(location.path.dropFirst(rootPath.count + 1))
    return relativePath.isEmpty ? location.path : relativePath
  }

  public var displayLabel: String {
    "\(displayPath):\(lineRange.label)"
  }

  public var serializedLabel: String {
    "\(Self.escapeSerializedPath(location.path)):\(lineRange.label)"
  }

  private static func validatedCommentText(_ text: String) throws -> String {
    let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedText.isEmpty else {
      throw ComposerSourceCommentValidationError.emptyCommentText
    }

    return trimmedText
  }

  private static func captureSelectedText(_ text: String) -> (text: String, wasTruncated: Bool) {
    guard text.utf8.count > selectedTextUTF8ByteLimit else {
      return (text, false)
    }

    var prefix = Array(text.utf8.prefix(selectedTextUTF8ByteLimit))
    if let captured = String(bytes: prefix, encoding: .utf8) {
      return (captured, true)
    }
    while !prefix.isEmpty {
      prefix.removeLast()
      if let captured = String(bytes: prefix, encoding: .utf8) {
        return (captured, true)
      }
    }

    return ("", true)
  }

  private static func escapeSerializedPath(_ path: String) -> String {
    path.unicodeScalars.reduce(into: "") { escaped, scalar in
      switch scalar.value {
      case 0x5C:
        escaped += "\\\\"
      case 0x0D:
        escaped += "\\r"
      case 0x0A:
        escaped += "\\n"
      default:
        escaped.unicodeScalars.append(scalar)
      }
    }
  }
}
