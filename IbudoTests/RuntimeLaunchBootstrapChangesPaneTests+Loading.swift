import IbudoCore
import IbudoDiffRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapChangesPaneTests {
  func testExpandingUnloadedFileAcquiresOnlyThatFileAndCoalescesDuplicates() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(
      with: harness.snapshot(
        generation: 1, paths: ["One.swift", "Two.swift"], loadState: .unloaded))
    await harness.waitUntil {
      model.presentationState == .ready
        && harness.sessionFactory.sessions.first?.renderedDocuments.last?.files[1].loadState
          == .unloaded
    }
    let identity = harness.identity(generation: 1)
    let intent = DiffRendererIntent.requestFileDiff(
      DiffFileDiffRequestIntent(path: RepositoryRelativePath(rawValue: "Two.swift")!))
    let renderedCountBeforeRequest = try XCTUnwrap(
      harness.sessionFactory.sessions.first?.renderedDocuments.count)

    XCTAssertTrue(model.consumeRendererIntent(intent, identity: identity))
    XCTAssertFalse(model.consumeRendererIntent(intent, identity: identity))
    await harness.waitForFileAcquisitionCount(1)
    XCTAssertEqual(harness.fileAcquisitionRequests.map(\.1.rawValue), ["Two.swift"])
    XCTAssertEqual(model.lastSafeDocument?.files[1].loadState, .loading)
    let rendersAfterRequest = try XCTUnwrap(
      harness.sessionFactory.sessions.first?.renderedDocuments.dropFirst(renderedCountBeforeRequest)
    )
    XCTAssertFalse(rendersAfterRequest.contains { $0.files[1].loadState == .loading })

    harness.completeNextFile(with: harness.loadedFile(path: "Two.swift"))
    await harness.waitUntil {
      model.lastSafeDocument?.files[1].loadState == nil
        && harness.sessionFactory.sessions.first?.replacedFiles.last?.hunks?.first?
          .lines.first?.content == "loaded"
    }
    XCTAssertEqual(model.lastSafeDocument?.files[1].hunks?.first?.lines.first?.content, "loaded")
    XCTAssertEqual(model.lastSafeDocument?.files[1].fileID, "file-1-1")
    XCTAssertEqual(model.lastSafeDocument?.summary.additions, 8)
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows[1].additions, 7)
    XCTAssertEqual(
      harness.sessionFactory.sessions.first?.renderedDocuments.count,
      renderedCountBeforeRequest)
  }

  func testExpandingMultipleUnloadedFilesPublishesEveryReplacement() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(
      with: harness.snapshot(
        generation: 1, paths: ["One.swift", "Two.swift"], loadState: .unloaded))
    await harness.waitUntil { model.presentationState == .ready }

    let identity = harness.identity(generation: 1)
    for path in ["One.swift", "Two.swift"] {
      let intent = DiffRendererIntent.requestFileDiff(
        DiffFileDiffRequestIntent(path: RepositoryRelativePath(rawValue: path)!))
      XCTAssertTrue(model.consumeRendererIntent(intent, identity: identity))
    }
    await harness.waitForFileAcquisitionCount(2)
    let session = try XCTUnwrap(harness.sessionFactory.sessions.first)
    session.suspendNextChangesPaneUpdate()

    harness.completeNextFile(with: harness.loadedFile(path: "One.swift"))
    await session.waitUntilChangesPaneUpdateSuspends()
    harness.completeNextFile(with: harness.loadedFile(path: "Two.swift"))
    await harness.waitUntil {
      model.lastSafeDocument?.files.allSatisfy { $0.loadState == nil } == true
    }
    for _ in 0..<100 { await Task.yield() }
    session.resumeChangesPaneUpdate()
    for _ in 0..<100 { await Task.yield() }

    XCTAssertEqual(
      session.replacedFiles.map(\.displayPath).sorted(),
      ["One.swift", "Two.swift"])
  }

  func testRefreshTargetsCapturedRepoAndKeepsLastSafeDocumentWhileRefreshing() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"]))
    await harness.waitUntil { model.presentationState == .ready }

    model.refresh()
    await harness.waitForAcquisitionCount(2)

    XCTAssertEqual(harness.refreshedRepoRoots, ["/captured/repo", "/captured/repo"])
    XCTAssertEqual(model.presentationState, .refreshing)
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.map(\.path.rawValue), ["One.swift"])
    XCTAssertEqual(harness.sessionFactory.sessions.count, 1)
  }

  func testModeChangeSupersedesOldAcquisitionWithoutRecreatingRenderer() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    model.selectMode(.staged)
    await harness.waitForAcquisitionCount(2)
    harness.complete(at: 0, with: harness.snapshot(generation: 1, paths: ["Old.swift"]))
    harness.complete(at: 1, with: harness.snapshot(generation: 2, paths: ["New.swift"]))
    await harness.waitUntil { model.presentationState == .ready }

    XCTAssertEqual(harness.acquiredModes, [.workingTree, .staged])
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.map(\.path.rawValue), ["New.swift"])
    XCTAssertEqual(harness.sessionFactory.sessions.count, 1)
  }
}

@MainActor
extension ChangesPaneRuntimeHarness {
  func loadedFile(path: String) -> DiffFile {
    DiffFile(
      fileID: "acquired", displayPath: path, oldDisplayPath: nil,
      status: path == "Two.swift" ? .added : .modified,
      stats: DiffStats(additions: 7, deletions: 0), language: "swift", isBinary: false,
      isGenerated: false, sizeClass: .renderable, sizeReasons: [],
      hunks: [
        DiffHunk(
          hunkID: "loaded-hunk", header: "@@ -1 +1 @@",
          oldRange: DiffRange(start: 1, count: 1), newRange: DiffRange(start: 1, count: 1),
          lines: [
            DiffLine(
              lineID: "loaded-line", kind: .addition, oldLineNumber: nil,
              newLineNumber: 1, content: "loaded")
          ])
      ], fallback: nil, lane: .unstaged)
  }
}
