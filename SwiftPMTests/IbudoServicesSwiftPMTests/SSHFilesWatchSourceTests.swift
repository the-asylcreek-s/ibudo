import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

struct SSHFilesWatchSourceTests {
  private let scope = try! LocalFileWatchScope.treeRoot(
    workspaceID: "workspace", workspaceTabID: "tab", rootPath: "/srv/app", sourcePaneContentID: "pane")

  /// Starts the source over `script`, one answer per poll; a poll past the script waits until cancelled.
  private func events(
    _ script: [Result<SSHFileWatchChanges, SSHRemoteFilesError>], count: Int,
    afters: Polls = Polls()
  ) async -> [LocalFileWatchEvent] {
    let polls = afters
    let source = SSHFilesWatchSource(
      changePacing: .zero, retryDelay: .milliseconds(1), maximumRetryDelay: .milliseconds(2)
    ) { _, after in
      let step = await polls.next(after: after)
      guard step < script.count else {
        try await Task.sleep(for: .seconds(60))
        throw CancellationError()
      }
      return try script[step].get()
    }
    let subscription = await LocalFileWatchService(source: source).startWatching(scope)
    defer { subscription.stop() }
    var found: [LocalFileWatchEvent] = []
    for await item in subscription.items {
      if case .event(let event) = item { found.append(event) }
      if found.count == count { break }
    }
    return found
  }

  @Test
  func theBaselineStartsTheWatchWithoutRescanningTheTree() async {
    // The coordinator has just listed the tree, so the first answer is not a change.
    let found = await events(
      [
        .success(.init(after: 5)),
        .success(.init(after: 6, changed: true, directories: [".", "src"], invalidatedDirectories: ["src/new"])),
      ], count: 1)
    #expect(found.map(\.kind) == [.directoryChanges])
    #expect(found.first?.changedPaths == ["/srv/app", "/srv/app/src"])
    #expect(found.first?.invalidatedDirectories == ["/srv/app/src/new"])
  }

  @Test
  func eachPollContinuesFromTheLastAnswer() async {
    let polls = Polls()
    _ = await events(
      [
        .success(.init(after: 5)), .success(.init(after: 7, changed: true, directories: ["."])),
        .success(.init(after: 9, changed: true, directories: ["."])),
      ], count: 2, afters: polls)
    #expect(await polls.afters.prefix(3) == [0, 5, 7])
  }

  @Test
  func aLostPositionRereadsTheTreeAtTheNextBaseline() async {
    let polls = Polls()
    let found = await events(
      [
        .success(.init(after: 5)), .success(.init(after: 0, changed: true, rescan: true)),
        .success(.init(after: 11)),
      ], count: 1, afters: polls)
    #expect(found.map(\.kind) == [.rescan])
    #expect(found.first?.changedPaths == ["/srv/app"])
    #expect(await polls.afters.prefix(3) == [0, 5, 0])
  }

  @Test
  func aFailedPollRetriesQuietlyAndRescansOnceItAnswers() async {
    let found = await events(
      [
        .success(.init(after: 5)), .failure(.staleContext), .failure(.unavailable),
        .success(.init(after: 8)),
      ], count: 1)
    #expect(found.map(\.kind) == [.rescan])
  }

  @Test
  func aFolderTheHelperCannotWatchIsAskedAgainLater() async {
    let polls = Polls()
    let found = await events(
      [.success(.init(after: 0, watching: false)), .success(.init(after: 3))], count: 1, afters: polls)
    #expect(found.map(\.kind) == [.rescan])
    #expect(await polls.afters.prefix(2) == [0, 0])
  }
}

private actor Polls {
  private(set) var afters: [UInt64] = []

  func next(after: UInt64) -> Int {
    afters.append(after)
    return afters.count - 1
  }
}
