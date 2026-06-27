import Foundation

public struct SnippetID: Hashable, Sendable, RawRepresentable, ExpressibleByStringLiteral {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init(_ rawValue: String) {
    self.rawValue = rawValue
  }

  public init(stringLiteral value: String) {
    rawValue = value
  }
}

public struct Snippet: Equatable, Sendable {
  public let id: SnippetID
  public let title: String
  public let body: String
  public let createdAt: Date
  public let updatedAt: Date

  public init(
    id: SnippetID,
    title: String,
    body: String,
    createdAt: Date,
    updatedAt: Date
  ) throws {
    let draft = try SnippetDraft(title: title, body: body).normalized()

    self.id = id
    self.title = draft.title
    self.body = draft.body
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }
}

public enum SnippetValidationError: Error, Equatable, Sendable {
  case emptyTitle
  case emptyBody
}

public struct SnippetDraft: Equatable, Sendable {
  public let title: String
  public let body: String

  public init(title: String, body: String) {
    self.title = title
    self.body = body
  }

  public func normalized() throws -> SnippetDraft {
    let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)

    guard !normalizedTitle.isEmpty else {
      throw SnippetValidationError.emptyTitle
    }

    guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw SnippetValidationError.emptyBody
    }

    return SnippetDraft(title: normalizedTitle, body: body)
  }
}
