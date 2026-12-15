import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@MainActor
@Suite("FileSearchRootIndexSwiftPMTests")
struct FileSearchRootIndexSwiftPMTests {
  @Test
  func firstRequestBuildsOnce() {
    let host = FakeHost()
    let index = FileSearchRootIndex(host: host)

    index.request()
    host.status = .ready(FileSearchIndexSummary())
    index.request()

    #expect(host.calls == ["start"])
    #expect(index.isWanted)
  }

  @Test
  func aRequestDuringARebuildJoinsIt() {
    let host = FakeHost()
    host.holdRebuilds = true
    let index = FileSearchRootIndex(host: host)

    let first = index.request()
    let second = index.request(paletteSessionID: 1)

    #expect(host.calls == ["start"])
    #expect(first != nil && second != nil)
  }

  @Test
  func aNewPaletteSessionRescansAFailedIndexOnce() {
    let host = FakeHost()
    let index = FileSearchRootIndex(host: host)
    index.request(paletteSessionID: 1)
    host.status = .failed(.failedIndexing, nil)
    host.calls.removeAll()

    index.request(paletteSessionID: 2)
    index.request(paletteSessionID: 2)

    #expect(host.calls == ["start"])
  }

  @Test
  func aNewPaletteSessionRescansWhenNothingReportsChanges() {
    let host = FakeHost()
    let index = FileSearchRootIndex(host: host)
    index.request(paletteSessionID: 1)
    host.status = .ready(FileSearchIndexSummary())
    host.calls.removeAll()

    index.request(paletteSessionID: 1)
    #expect(host.calls.isEmpty)

    index.request(paletteSessionID: 2)
    #expect(host.calls == ["rebuildStale"])
  }

  @Test
  func aNewPaletteSessionKeepsAnIndexThatTheFeedKeepsCurrent() {
    let host = FakeHost()
    host.reportsChanges = true
    let index = FileSearchRootIndex(host: host)
    index.request(paletteSessionID: 1)
    host.status = .ready(FileSearchIndexSummary())
    host.calls.removeAll()

    index.request(paletteSessionID: 2)

    #expect(host.calls.isEmpty)
  }

  @Test
  func retryingFailedRebuildsWithoutASession() {
    let host = FakeHost()
    let index = FileSearchRootIndex(host: host)
    index.request()
    host.status = .unavailable(.noSelectedRoot)
    host.calls.removeAll()

    index.request()
    #expect(host.calls.isEmpty)
    index.request(retryingFailed: true)
    #expect(host.calls == ["start"])
  }

  @Test
  func aChangeToAnUnwantedRootOnlyMarksItStale() {
    let host = FakeHost()
    let index = FileSearchRootIndex(host: host)

    index.noteChange()

    #expect(host.calls == ["markStale"])
  }

  @Test
  func aChangeToAWantedRootNeverRebuilds() {
    let host = FakeHost()
    let index = FileSearchRootIndex(host: host)
    index.request()
    host.status = .ready(FileSearchIndexSummary())
    host.calls.removeAll()

    index.noteChange()

    #expect(host.calls.isEmpty)
  }
}

@MainActor
private final class FakeHost: FileSearchIndexHost {
  var status: FileSearchIndexStatus = .idle
  var reportsChanges = false
  var calls: [String] = []
  var holdRebuilds = false
  private var running: Task<Void, Never>?

  var indexStatus: FileSearchIndexStatus { status }
  var inFlightRebuild: Task<Void, Never>? { running }

  func markIndexStale() { calls.append("markStale") }

  func startRebuild() -> Task<Void, Never>? {
    calls.append("start")
    return makeRebuild()
  }

  func rebuildStale() -> Task<Void, Never>? {
    calls.append("rebuildStale")
    return makeRebuild()
  }

  private func makeRebuild() -> Task<Void, Never>? {
    guard holdRebuilds else { return nil }
    let task = Task<Void, Never> { @MainActor in _ = try? await Task.sleep(nanoseconds: 60_000_000_000) }
    running = task
    return task
  }
}
