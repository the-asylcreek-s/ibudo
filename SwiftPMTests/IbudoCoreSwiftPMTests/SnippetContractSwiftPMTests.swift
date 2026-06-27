import Foundation
import IbudoCore
import Testing

@Suite("SnippetContract")
struct SnippetContractSwiftPMTests {
  @Test
  func snippetIdentifierExposesRawValue() {
    #expect(SnippetID("id-1").rawValue == "id-1")
  }

  @Test
  func snippetsCanShareTitlesWithDifferentIdentifiers() throws {
    let createdAt = Date(timeIntervalSince1970: 1)
    let first = try Snippet(
      id: "snippet-1",
      title: "Deploy",
      body: "echo first",
      createdAt: createdAt,
      updatedAt: createdAt)
    let second = try Snippet(
      id: "snippet-2",
      title: "Deploy",
      body: "echo second",
      createdAt: createdAt,
      updatedAt: createdAt)

    #expect(first.title == second.title)
    #expect(first.id != second.id)
  }

  @Test
  func snippetInitializerTrimsTitle() throws {
    let createdAt = Date(timeIntervalSince1970: 1)

    let snippet = try Snippet(
      id: "snippet-1",
      title: "  Deploy  ",
      body: "echo hi",
      createdAt: createdAt,
      updatedAt: createdAt)

    #expect(snippet.title == "Deploy")
  }

  @Test
  func snippetInitializerRejectsBlankTitle() {
    let createdAt = Date(timeIntervalSince1970: 1)

    expectSnippetValidationError(.emptyTitle) {
      try Snippet(
        id: "snippet-1",
        title: "  \n\t",
        body: "echo hi",
        createdAt: createdAt,
        updatedAt: createdAt)
    }
  }

  @Test
  func snippetInitializerRejectsWhitespaceOnlyBody() {
    let createdAt = Date(timeIntervalSince1970: 1)

    expectSnippetValidationError(.emptyBody) {
      try Snippet(
        id: "snippet-1",
        title: "Deploy",
        body: "  \n\t",
        createdAt: createdAt,
        updatedAt: createdAt)
    }
  }

  @Test
  func normalizedDraftTrimsTitleAndPreservesBody() throws {
    let draft = SnippetDraft(title: "  Deploy  ", body: "  echo hi\n")

    let normalized = try draft.normalized()

    #expect(normalized.title == "Deploy")
    #expect(normalized.body == "  echo hi\n")
  }

  @Test
  func normalizedDraftRejectsBlankTitle() {
    expectSnippetValidationError(.emptyTitle) {
      try SnippetDraft(title: "  \n\t", body: "echo hi").normalized()
    }
  }

  @Test
  func normalizedDraftRejectsWhitespaceOnlyBody() {
    expectSnippetValidationError(.emptyBody) {
      try SnippetDraft(title: "Deploy", body: "  \n\t").normalized()
    }
  }

  private func expectSnippetValidationError(
    _ expectedError: SnippetValidationError,
    _ operation: () throws -> some Any
  ) {
    do {
      _ = try operation()
      Issue.record("Expected \(expectedError)")
    } catch let error as SnippetValidationError {
      #expect(error == expectedError)
    } catch {
      Issue.record("Expected \(expectedError), got \(error)")
    }
  }
}
