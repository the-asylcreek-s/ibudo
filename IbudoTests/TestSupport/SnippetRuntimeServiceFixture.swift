import Foundation
import IbudoCore
import IbudoDiagnostics
import XCTest

actor SnippetRuntimeServiceFixture: ServerSnippetsServing {
  private var snippets: [Snippet]
  private var revision: UInt64 = 1
  private var readContinuation: CheckedContinuation<ServerServiceResult<Snippet?>, Error>?
  private var shouldSuspendRead = false
  var readStarted: Bool { readContinuation != nil }
  private let identity = ServerIdentity(serverID: "owner", epoch: "epoch")
  private(set) var createCount = 0
  private(set) var listCount = 0
  private var acceptsCreates = false
  private let listFailure: Error?
  init(snippets: [Snippet], listFailure: Error? = nil) {
    self.snippets = snippets
    self.listFailure = listFailure
  }
  private var cursor: ServerChangeCursor {
    ServerChangeCursor(identity: identity, revision: revision)
  }
  func listSnippets() async throws -> ServerServiceResult<[Snippet]> {
    listCount += 1
    if let listFailure { throw listFailure }
    return .init(value: snippets, cursor: cursor)
  }
  func snippet(id: SnippetID) async throws -> ServerServiceResult<Snippet?> {
    if shouldSuspendRead {
      return try await withCheckedThrowingContinuation { readContinuation = $0 }
    }
    return .init(value: snippets.first { $0.id == id }, cursor: cursor)
  }
  func acceptCreates() { acceptsCreates = true }
  func suspendRead() { shouldSuspendRead = true }
  func finishRead(_ snippet: Snippet) {
    readContinuation?.resume(returning: .init(value: snippet, cursor: cursor))
    readContinuation = nil
    shouldSuspendRead = false
  }
  func create(id: SnippetID, draft: SnippetDraft) async throws -> ServerServiceResult<Snippet?> {
    createCount += 1
    if acceptsCreates {
      let created = try Snippet(
        id: id, title: draft.title, body: draft.body, createdAt: .distantPast,
        updatedAt: .distantPast)
      snippets.append(created)
      revision += 1
      return .init(value: created, cursor: cursor)
    }
    throw ServerSnippetMutationError.unconfirmed(
      ServerSnippetOperation(id: "original-operation", identity: identity))
  }
  func update(id: SnippetID, draft: SnippetDraft) async throws -> ServerServiceResult<Snippet?> {
    throw ServerServiceError.disconnected
  }
  func delete(id: SnippetID) async throws -> ServerServiceResult<Bool> {
    throw ServerServiceError.disconnected
  }
  func waitForChanges(after cursor: ServerChangeCursor) async throws -> ServerChangeCursor {
    if cursor != self.cursor { return self.cursor }
    try await Task.sleep(for: .milliseconds(10))
    return self.cursor
  }
  func replace(_ snippets: [Snippet]) {
    self.snippets = snippets
    revision += 1
  }
}

extension SnippetRuntimeServiceFixture {
  /// Polls until the runtime has left its initial load, whether it succeeded or failed.
  @MainActor
  static func waitForLoad(_ runtime: IbudoRuntime) async {
    for _ in 0..<2500 where runtime.snippetsLoadState == .loading {
      try? await Task.sleep(for: .milliseconds(2))
    }
    if runtime.snippetsLoadState == .loading {
      XCTFail("snippets were still loading after 5 s")
    }
  }
}
