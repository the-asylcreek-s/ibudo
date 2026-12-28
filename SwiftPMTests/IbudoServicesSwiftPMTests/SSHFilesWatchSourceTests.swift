import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

// A watch that never yields the awaited events fails the test instead of hanging the run.
@Suite(.timeLimit(.minutes(1)))
struct SSHFilesWatchSourceTests {
  private let scope = try! LocalFileWatchScope.treeRoot(
    workspaceID: "workspace", workspaceTabID: "tab", rootPath: "/srv/app", sourcePaneContentID: "pane")

  private let previewScope: LocalFileWatchScope = {
    let profile = try! SSHProfileEditableDraft(displayName: "remote", address: "remote.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let location = try! RemoteFileLocation(
      sourcePaneContentID: "ssh", launchIdentity: SSHPaneLaunchIdentity(profile: profile),
      rootPath: "/srv/app", path: "/srv/app/src/main.go")
    return try! .previewPane(
      workspaceID: "workspace", workspaceTabID: "tab", paneID: "preview",
      context: FilePreviewPaneContext(location: .remote(location)),
      recoveryRootPath: FilePreviewLocation.remote(location).previewWatchRootPath)
  }()

  /// Starts the source over `script`, one answer per poll; a poll past the script waits until cancelled.
  /// A preview scope is polled with the preview poll, a tree scope with the tree poll.
  private func events(
    _ script: [Result<SSHFileWatchChanges, SSHRemoteFilesError>], count: Int,
    afters: Polls = Polls(), watching: LocalFileWatchScope? = nil
  ) async -> [LocalFileWatchEvent] {
    let polls = afters
    let answer: @Sendable (UInt64) async throws -> SSHFileWatchChanges = { after in
      let step = await polls.next(after: after)
      guard step < script.count else {
        try await Task.sleep(for: .seconds(60))
        throw CancellationError()
      }
      return try script[step].get()
    }
    let source = SSHFilesWatchSource(
      changePacing: .zero, retryDelay: .milliseconds(1), maximumRetryDelay: .milliseconds(2),
      poll: { _, after in try await answer(after) },
      previewPoll: { _, after in try await answer(after) })
    let subscription = await LocalFileWatchService(source: source).startWatching(watching ?? scope)
    defer { subscription.stop() }
    var found: [LocalFileWatchEvent] = []
    for await item in subscription.items {
      if case .event(let event) = item { found.append(event) }
      if found.count == count { break }
    }
    return found
  }

  @Test
  func theBaselineRescansTheTree() async {
    // Opening the panel lists only the root, so expanded folders may have changed unwatched.
    let found = await events(
      [
        .success(.init(after: 5)),
        .success(.init(after: 6, changed: true, directories: [".", "src"], invalidatedDirectories: ["src/new"])),
      ], count: 2)
    #expect(found.map(\.kind) == [.rescan, .directoryChanges])
    #expect(found.first?.changedPaths == ["/srv/app"])
    #expect(found.last?.changedPaths == ["/srv/app", "/srv/app/src"])
    #expect(found.last?.invalidatedDirectories == ["/srv/app/src/new"])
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

  @Test
  func aPreviewInAFolderTheHelperCannotWatchRereadsTheFileAtEachRetry() async {
    let polls = Polls()
    let found = await events(
      [
        .success(.init(after: 0, watching: false)), .success(.init(after: 0, watching: false)),
        .success(.init(after: 0, watching: false)),
      ], count: 2, afters: polls, watching: previewScope)
    #expect(found.map(\.kind) == [.rescan, .rescan])
    #expect(found.first?.changedPaths == ["/srv/app/src"])
  }

  @Test
  func aPreviewInAFolderTheHelperRefusesRereadsTheFileAtEachRetry() async {
    let found = await events(
      [.failure(.readFailure(.tooBroad)), .failure(.readFailure(.tooBroad))],
      count: 2, watching: previewScope)
    #expect(found.map(\.kind) == [.rescan, .rescan])
  }

  @Test
  func theFirstBaselineOfAPreviewRereadsTheFileOnce() async {
    // A write between the preview's first read and the baseline is in no later answer.
    let found = await events(
      [
        .success(.init(after: 5)), .success(.init(after: 5)),
        .success(.init(after: 6, changed: true, paths: ["main.go"])),
      ], count: 2, watching: previewScope)
    #expect(found.map(\.kind) == [.rescan, .directoryChanges])
    #expect(found.first?.changedPaths == ["/srv/app/src"])
  }

  @Test
  func aWriteToThePreviewedFileReportsItsFolderOnce() async {
    let found = await events(
      [
        .success(.init(after: 5)),
        .success(.init(after: 6, changed: true, paths: ["main.go", "sub/other.go"])),
      ], count: 2, watching: previewScope)
    #expect(found.map(\.kind) == [.rescan, .directoryChanges])
    #expect(found.last?.changedPaths == ["/srv/app/src"])
    #expect(found.last?.invalidatedDirectories == [])
  }

  @Test
  func onlyAChangeOfThePreviewedFileRereadsIt() async {
    let found = await events(
      [
        .success(.init(after: 5)),
        .success(.init(after: 6, changed: true, paths: ["sub/main.go"])),
        .success(.init(after: 7, changed: true, paths: [".main.go.swp", "other.go"])),
        .success(.init(after: 8, changed: true, paths: ["other.go", "main.go"])),
      ], count: 2, watching: previewScope)
    #expect(found.map(\.kind) == [.rescan, .directoryChanges])
    #expect(found.last?.changedPaths == ["/srv/app/src"])
  }

  @Test
  func aGapInThePreviewWatchRereadsTheFile() async {
    let found = await events(
      [.success(.init(after: 5)), .failure(.staleContext), .success(.init(after: 8))],
      count: 2, watching: previewScope)
    #expect(found.map(\.kind) == [.rescan, .rescan])
    #expect(found.last?.changedPaths == ["/srv/app/src"])
  }

  @Test
  func aSourceWithoutAPreviewPollDoesNotFollowAPreview() async {
    let source = SSHFilesWatchSource(poll: { _, _ in SSHFileWatchChanges(after: 1) })
    var items = await source.stream(for: previewScope).makeAsyncIterator()
    #expect(await items.next() == nil)
  }
}

private actor Polls {
  private(set) var afters: [UInt64] = []

  func next(after: UInt64) -> Int {
    afters.append(after)
    return afters.count - 1
  }
}
