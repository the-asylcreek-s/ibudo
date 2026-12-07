import Foundation
import IbudoCore
import Testing

@Suite("SnippetContract")
struct SnippetContractSwiftPMTests {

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
