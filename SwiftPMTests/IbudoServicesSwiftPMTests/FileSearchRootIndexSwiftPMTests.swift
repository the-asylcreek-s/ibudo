import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@MainActor
@Suite("FileSearchRootIndexSwiftPMTests")
struct FileSearchRootIndexSwiftPMTests {
  @Test
  func firstRequestBuildsAndWatchesOnce() {
    let host = FakeHost()
    let index = FileSearchRootIndex(host: host, minimumCooldown: { .zero })

    index.request()
    host.status = .ready(FileSearchIndexSummary())
    index.request()

    #expect(host.calls == ["watch", "start", "watch"])
    #expect(index.isWanted)
  }

  @Test
  func aNewPaletteSessionRescansAFailedIndexOnce() {
    let host = FakeHost()
    let index = FileSearchRootIndex(host: host, minimumCooldown: { .zero })
    index.request(paletteSessionID: 1)
    host.status = .failed(.failedIndexing, nil)
    host.calls.removeAll()

    index.request(paletteSessionID: 2)
    index.request(paletteSessionID: 2)

    #expect(host.calls == ["watch", "start", "watch"])
  }

  @Test
  func aNewPaletteSessionRescansWhenNothingReportsChanges() {
    let host = FakeHost()
    let index = FileSearchRootIndex(host: host, minimumCooldown: { .zero })
    index.request(paletteSessionID: 1)
    host.status = .ready(FileSearchIndexSummary())
    host.calls.removeAll()

    index.request(paletteSessionID: 1)
    #expect(host.calls == ["watch"])

    index.request(paletteSessionID: 2)
    #expect(host.calls == ["watch", "watch", "rebuildStale"])
  }

  @Test
  func aNewPaletteSessionKeepsAnIndexThatAWatchKeepsCurrent() {
    let host = FakeHost()
    host.reportsChanges = true
    let index = FileSearchRootIndex(host: host, minimumCooldown: { .zero })
    index.request(paletteSessionID: 1)
    host.status = .ready(FileSearchIndexSummary())
    host.calls.removeAll()

    index.request(paletteSessionID: 2)

    #expect(host.calls == ["watch"])
  }

  @Test
  func retryingFailedRebuildsWithoutASession() {
    let host = FakeHost()
    let index = FileSearchRootIndex(host: host, minimumCooldown: { .zero })
    index.request()
    host.status = .unavailable(.noSelectedRoot)
    host.calls.removeAll()

    index.request()
    #expect(host.calls == ["watch"])
    index.request(retryingFailed: true)
    #expect(host.calls == ["watch", "watch", "start"])
  }

  @Test
  func aChangeToAnUnwantedRootOnlyMarksItStale() {
    let host = FakeHost()
    let index = FileSearchRootIndex(host: host, minimumCooldown: { .zero })

    index.noteChange()

    #expect(host.calls == ["markStale"])
  }

  @Test
  func changesDuringARebuildCoalesceIntoOneFollowUp() async {
    let host = FakeHost()
    let index = FileSearchRootIndex(host: host, minimumCooldown: { .zero })
    index.request()
    host.status = .ready(FileSearchIndexSummary())
    host.calls.removeAll()
    host.holdRebuilds = true

    index.noteChange()
    index.noteChange()
    index.noteChange()
    #expect(host.calls == ["rebuildStale"])

    host.holdRebuilds = false
    host.finishRunningRebuild()
    await host.waitForRebuildStaleCount(2)

    #expect(host.calls == ["rebuildStale", "rebuildStale"])
  }
}

@MainActor
private final class FakeHost: FileSearchIndexHost {
  var status: FileSearchIndexStatus = .idle
  var reportsChanges = false
  var calls: [String] = []
  var holdRebuilds = false
  private var running: Task<Void, Never>?
  private var release: AsyncStream<Void>.Continuation?
  private var rebuildStaleWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
  private var rebuildStaleCount = 0

  var indexStatus: FileSearchIndexStatus { status }
  var inFlightRebuild: Task<Void, Never>? { running }

  func watchRoot() { calls.append("watch") }
  func markIndexStale() { calls.append("markStale") }

  func startRebuild() -> Task<Void, Never>? {
    calls.append("start")
    return makeRebuild()
  }

  func rebuildStale() -> Task<Void, Never>? {
    calls.append("rebuildStale")
    rebuildStaleCount += 1
    let task = makeRebuild()
    for (count, waiter) in rebuildStaleWaiters where count <= rebuildStaleCount {
      waiter.resume()
    }
    rebuildStaleWaiters.removeAll { $0.0 <= rebuildStaleCount }
    return task
  }

  func finishRunningRebuild() { release?.yield() }

  func waitForRebuildStaleCount(_ count: Int) async {
    guard rebuildStaleCount < count else { return }
    await withCheckedContinuation { rebuildStaleWaiters.append((count, $0)) }
  }

  private func makeRebuild() -> Task<Void, Never>? {
    guard holdRebuilds else { return nil }
    let (stream, continuation) = AsyncStream<Void>.makeStream()
    release = continuation
    let task = Task { @MainActor [weak self] in
      for await _ in stream { break }
      self?.running = nil
    }
    running = task
    return task
  }
}
